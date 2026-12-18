# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AbstractAttributeRenderer do
  def render(value)
    described_class.new(:abstract, [value]).render
  end

  it 'keeps formatting that changes meaning' do
    abstract = '<p><i>Homo sapiens</i> and CO<sub>2</sub></p>'

    expect(render(abstract)).to include(abstract)
  end

  it 'leaves out the Word markup saved with a pasted abstract' do
    html = render('<!-- [if gte mso 10]><style>table.MsoNormalTable {}</style><![endif]-->' \
                  '<p class="MsoNormal">Text</p>')

    expect(html).to include('<p>Text</p>')
    expect(html).not_to include('Mso')
  end

  it 'does not run scripts saved in an abstract' do
    html = render('<p onclick="steal()">Text</p><script>steal()</script><a href="javascript:steal()">link</a>')

    expect(html).not_to include('steal')
  end

  it 'shows a less-than sign in a plain-text abstract' do
    expect(render('Significant at p < 0.05')).to include('Significant at p &lt; 0.05')
  end
end
