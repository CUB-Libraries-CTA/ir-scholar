# frozen_string_literal: true

module Scholar
  # Cleans the HTML of the abstract with HtmlCleaner before it's saved, for deposits, edits
  # and Bulkrax imports alike. Added to the actor stack in config/initializers/hyrax.rb.
  class CleanAbstractActor < Hyrax::Actors::AbstractActor
    def create(env)
      clean_abstract(env)
      next_actor.create(env)
    end

    def update(env)
      clean_abstract(env)
      next_actor.update(env)
    end

    private

    def clean_abstract(env)
      return unless env.attributes.key?(:abstract)

      abstract = env.attributes[:abstract]
      env.attributes[:abstract] = if abstract.is_a?(Array)
                                    abstract.map { |value| HtmlCleaner.clean_if_html(value) }
                                  else
                                    HtmlCleaner.clean_if_html(abstract)
                                  end
    end
  end
end
