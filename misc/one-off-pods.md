# One-off pods for maintenance tasks

Use a one-off pod for a rake task or `rails runner` script that runs for a long time or
loads a lot of objects, such as the `scholar:fedora`, `scholar:solr` or
`scholar:thumbnails` reports, or for a shell or Rails console to work in by hand.

Running these in the web pod (`kubectl exec` into `ir-web-scholar`) shares its memory with
Puma. The web container's limit is 1Gi and Puma uses about 400Mi, while every `rails
runner` or rake task boots another full copy of the app. A report plus a second runner was
enough to OOM-kill the web container on test and take the site down while it restarted.

A one-off pod runs in a Kubernetes Job built from the web deployment's pod template: the
same image, environment, secrets and volumes, but its own memory and no web traffic. The
Job deletes itself after it finishes, and the task's output is saved on the shared `/tmp`,
so nothing needs cleaning up afterwards.

The commands below work in zsh and bash. You need `kubectl` pointed at the cluster, and
`jq`.

## Running a task

### 1. Set up the run

```sh
kubectl config current-context    # check this is the cluster you mean before going on
NS=scholar
NAME=duplicate-proxies            # lowercase letters, digits and dashes, at most 40
STAMP=$(date -u +%Y%m%d-%H%M%S)
RUN=$STAMP-$NAME
JOB=oneoff-$NAME-${STAMP#*-}
DIR=/tmp/oneoff/$RUN
WEB=$(kubectl -n $NS get pods -l app=ir-web-scholar --field-selector=status.phase=Running \
  -o jsonpath='{.items[0].metadata.name}')
```

Each run gets a directory on the shared `/tmp`, `/tmp/oneoff/<run>/`, for the task's code
(`code/`) and its output (`run.log`). Make it through the web pod, which mounts the same
share, removing runs older than 30 days on the way:

```sh
kubectl -n $NS exec $WEB -c ir-web-scholar -- sh -c \
  'mkdir -p /tmp/oneoff && find /tmp/oneoff -mindepth 1 -maxdepth 1 -type d -mtime +30 -exec rm -rf {} + && mkdir "$1"' \
  sh $DIR
```

### 2. Copy in the code

Ruby buffers its output when it goes to a pipe, so the log would stay empty until the task
ended, or for good if it was killed. `_sync.rb` turns that off; the Job loads it into every
Ruby process through `RUBYOPT`.

```sh
STAGE=$(mktemp -d)
echo '$stdout.sync = true; $stderr.sync = true' > $STAGE/_sync.rb
```

For a task that is in the deployed image, that is all the code needed:

```sh
TASK='bundle exec rake scholar:fedora:duplicate_member_proxies'
```

Put environment variables like `IDS=` after the task name, where rake reads them:
`bundle exec rake scholar:fedora:delete_duplicate_member_proxies IDS=abc,def`.

For code that isn't deployed yet, copy the files in and write a `_run.rb` that loads them
and runs what you need. Several steps, such as deleting and then checking the result, can
go in the same `_run.rb` so they share one app boot:

```sh
cp app/services/scholar/duplicate_member_proxies.rb $STAGE/
cat > $STAGE/_run.rb <<EOF
load '$DIR/code/duplicate_member_proxies.rb'
Scholar::DuplicateMemberProxies.run(ids: 'wh246v12p', dry_run: true)
EOF
TASK="bundle exec rails runner $DIR/code/_run.rb"
```

Then copy everything in at once:

```sh
kubectl -n $NS cp -c ir-web-scholar $STAGE $WEB:$DIR/code
rm -rf $STAGE
```

### 3. Build the Job

```sh
WRAPPER='set -o pipefail
eval "$ONEOFF_COMMAND" 2>&1 | tee -a "$ONEOFF_DIR/run.log"
status=$?
rm -rf "$ONEOFF_DIR/code"
echo "oneoff: exit $status" | tee -a "$ONEOFF_DIR/run.log"
exit $status'

kubectl -n $NS get deploy ir-web-scholar -o json | jq \
  --arg ns $NS --arg job $JOB --arg run $RUN --arg dir $DIR --arg task "$TASK" --arg wrapper "$WRAPPER" '
  {app: "scholar-oneoff", "oneoff-run": $run} as $labels |
  {apiVersion: "batch/v1", kind: "Job",
   metadata: {name: $job, namespace: $ns, labels: $labels},
   spec: {backoffLimit: 0, activeDeadlineSeconds: 21600, ttlSecondsAfterFinished: 600,
     template: {metadata: {labels: $labels},
       spec: (.spec.template.spec
         | del(.initContainers)
         | .restartPolicy = "Never"
         | .containers |= map(
             del(.readinessProbe, .livenessProbe, .startupProbe, .ports, .args)
             | .name = "task"
             | .command = ["sh", "-c", $wrapper]
             | .env = (.env // []) + [
                 {name: "ONEOFF_DIR", value: $dir},
                 {name: "ONEOFF_COMMAND", value: $task},
                 {name: "RUBYOPT", value: ("-r" + $dir + "/code/_sync.rb")}]
             | .resources = {requests: {cpu: "200m", memory: "1Gi"}, limits: {memory: "2Gi"}}))}}}' \
  > $JOB.json
```

In the pod, the wrapper runs the task, copies its output to `run.log`, removes `code/`
whatever the outcome, and exits with the task's status, which decides whether the Job
failed. `pipefail` keeps `tee` from hiding a failure.

Each change from the web deployment's template is there for a reason:

- **labels** become `app: scholar-oneoff`. The `scholar-saml` Service sends traffic to
  every pod labelled `app: ir-web-scholar`, so a pod that kept that label would start
  getting web requests.
- **init container, probes and ports** are dropped: nothing waits on this pod, and a
  readiness probe would never pass without Puma.
- **`backoffLimit: 0`** and **`restartPolicy: Never`** keep a failed task from running
  again.
- **`activeDeadlineSeconds`** (6 hours) kills a task that hangs.
- **`ttlSecondsAfterFinished`** deletes the Job and its pod 10 minutes after it ends; until
  then `kubectl -n $NS describe job $JOB` shows why it ended.
- **`resources`** gives the task its own memory, separate from the web pods. For more,
  raise the limit; for less than 1Gi, lower the request to match, or Kubernetes rejects
  the Job.
- **`RUBYOPT`** is added to the container's environment. The deployment doesn't set one
  today; if it ever does, add `_sync.rb` to its value instead of replacing it.

Check `$JOB.json` before applying it, especially the labels and `ONEOFF_COMMAND`.

### 4. Run it and follow it

```sh
kubectl -n $NS apply -f $JOB.json && rm $JOB.json
kubectl -n $NS get pods -l job-name=$JOB -w   # Ctrl-C once it is Running
kubectl -n $NS logs -f job/$JOB               # the task's output; Ctrl-C leaves it running
kubectl -n $NS get job $JOB                   # Complete or Failed
```

If it failed, see why:

```sh
kubectl -n $NS get pods -l job-name=$JOB \
  -o jsonpath='{.items[0].status.containerStatuses[0].state.terminated.reason}'
```

`OOMKilled` means the memory limit needs raising, `DeadlineExceeded` that it ran past
`activeDeadlineSeconds`, and `Error` that the task itself failed (see the log).

### 5. Read the log afterwards

The log outlives the Job:

```sh
kubectl -n $NS exec $WEB -c ir-web-scholar -- ls -l /tmp/oneoff       # runs, oldest first
kubectl -n $NS exec $WEB -c ir-web-scholar -- cat $DIR/run.log
```

Every pod that mounts the share can read these, including the Sidekiq workers, so don't
print secrets.

### Cleanup

There is nothing to clean up: the Job deletes itself, the wrapper deletes `code/`, and
step 1 removes run directories older than 30 days. If the pod is killed instead (deadline,
OOM), its `code/` stays until then. To stop a task early, or clear every one-off Job:

```sh
kubectl -n $NS delete job $JOB
kubectl -n $NS delete jobs -l app=scholar-oneoff
```

## An idle pod

For a shell or a Rails console, start a pod that only sleeps until its deadline. It
needs no code, just step 1's variables (without `DIR`) and this Job:

```sh
kubectl -n $NS get deploy ir-web-scholar -o json | jq --arg ns $NS --arg job $JOB --arg run $RUN '
  {app: "scholar-oneoff", "oneoff-run": $run} as $labels |
  {apiVersion: "batch/v1", kind: "Job",
   metadata: {name: $job, namespace: $ns, labels: $labels},
   spec: {backoffLimit: 0, activeDeadlineSeconds: 7200, ttlSecondsAfterFinished: 600,
     template: {metadata: {labels: $labels},
       spec: (.spec.template.spec
         | del(.initContainers)
         | .restartPolicy = "Never"
         | .containers |= map(
             del(.readinessProbe, .livenessProbe, .startupProbe, .ports, .args)
             | .name = "task"
             | .command = ["sleep", "7200"]
             | .resources = {requests: {cpu: "200m", memory: "1Gi"}, limits: {memory: "2Gi"}}))}}}' \
  | kubectl -n $NS apply -f -

# kubectl wait fails at once if no pod matches yet, so wait for the Job to create it first
until kubectl -n $NS get pods -l job-name=$JOB -o name | grep -q .; do sleep 2; done
kubectl -n $NS wait --for=condition=Ready pod -l job-name=$JOB --timeout=5m
POD=$(kubectl -n $NS get pods -l job-name=$JOB -o jsonpath='{.items[0].metadata.name}')
kubectl -n $NS exec -it $POD -- sh                          # a shell
kubectl -n $NS exec -it $POD -- bundle exec rails console   # or a console
```

It stops after 2 hours (`activeDeadlineSeconds` and the `sleep`; change both for longer).
Delete it when you are done rather than leaving it to the deadline, since it holds its
memory until then:

```sh
kubectl -n $NS delete job $JOB
```

Commands typed by hand aren't logged. For a long one, such as a `find -delete` over the
shared `/tmp`, start it detached with its output in a run directory, so a dropped
`kubectl exec` connection doesn't lose its results. Keep the log inside the run directory
(not loose in `/tmp/oneoff`), so it is removed with the other old runs:

```sh
kubectl -n $NS exec $POD -- sh -c \
  "mkdir -p /tmp/oneoff/$RUN && setsid nohup sh -c 'cd /tmp && find . -maxdepth 1 -name \"magick-*\" -mtime +1 -delete; echo \"find exit \$?\"' \
   > /tmp/oneoff/$RUN/run.log 2>&1 &"
kubectl -n $NS exec $POD -- cat /tmp/oneoff/$RUN/run.log    # later, for the result
```

## Example: duplicate member proxies

`Scholar::DuplicateMemberProxies` (see `lib/tasks/fedora.rake`) was first run on test this
way, before it was deployed:

1. A dry run with the Solr narrowing checked 304 works in about 2.5 minutes, so the full
   Sipity scan of about 23,500 works was only needed as a final check.
2. A delete on one work (`IDS=736666269`) and a dry run again came back clean, before the
   rest of the 304 were cleaned the same way.

One lesson from those runs: the bulk delete's pod was deleted before anyone saved its log,
which is why logs now go to `/tmp/oneoff`.
