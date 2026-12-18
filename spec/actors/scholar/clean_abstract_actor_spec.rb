# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::CleanAbstractActor do
  subject(:actor) { described_class.new(next_actor) }

  let(:next_actor) { instance_double(Hyrax::Actors::Terminator, create: true, update: true) }
  let(:word_html) { '<p><!-- [if gte mso 9]><xml><w:WordDocument/></xml><![endif]--></p><p class="MsoNormal">Text</p>' }
  let(:attributes) { { title: ['A title'], abstract: [word_html, 'Significant at p < 0.05'] } }
  let(:env) { Hyrax::Actors::Environment.new(Article.new, nil, attributes) }

  it 'cleans the abstract before the work is created' do
    actor.create(env)

    expect(next_actor).to have_received(:create).with(env)
    expect(env.attributes[:abstract]).to eq(['<p>Text</p>', 'Significant at p < 0.05'])
  end

  it 'cleans the abstract before the work is updated' do
    actor.update(env)

    expect(next_actor).to have_received(:update).with(env)
    expect(env.attributes[:abstract]).to eq(['<p>Text</p>', 'Significant at p < 0.05'])
  end

  it 'cleans an abstract given as a single value' do
    attributes[:abstract] = word_html

    actor.create(env)

    expect(env.attributes[:abstract]).to eq('<p>Text</p>')
  end

  it 'leaves the attributes alone when there is no abstract' do
    attributes.delete(:abstract)

    actor.update(env)

    expect(env.attributes).not_to have_key(:abstract)
    expect(next_actor).to have_received(:update).with(env)
  end

  it 'runs before the attributes are applied to the work' do
    actors = Hyrax::CurationConcern.actor_factory.middlewares.map(&:klass)

    expect(actors.index(described_class)).to be < actors.index(Hyrax::Actors::ModelActor)
  end
end
