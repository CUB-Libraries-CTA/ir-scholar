require 'redis'
config = YAML.safe_load(ERB.new(IO.read(Rails.root.join('config', 'redis.yml'))).result)[Rails.env].with_indifferent_access

## CUBL Change:
# Hyrax 3.x still reads Redis.current (RedisEventStore, LockManager), so it has to be set,
# but redis-rb 4.6+ warns on every Redis.current call. Remove this once Hyrax no longer
# depends on Redis.current.
Redis.silence_deprecations = true
Redis.current = Redis.new(config.merge(thread_safe: true))
