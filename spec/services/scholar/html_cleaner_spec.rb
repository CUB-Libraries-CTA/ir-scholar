# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::HtmlCleaner do
  describe '.clean' do
    it 'removes the Word document settings hidden in conditional comments' do
      html = '<p><!-- [if gte mso 9]><xml><w:WordDocument><w:View>Normal</w:View></w:WordDocument></xml>' \
             '<![endif]--></p><p>Text</p>'

      expect(described_class.clean(html)).to eq('<p>Text</p>')
    end

    it 'removes style and script elements with their contents' do
      html = '<style>p {color: red}</style><script>alert(1)</script><p>Text</p>'

      expect(described_class.clean(html)).to eq('<p>Text</p>')
    end

    it 'keeps formatting that changes meaning' do
      html = '<p><i>Homo sapiens</i>, CO<sub>2</sub>, 1.5<sup>o</sup>C, <strong>bold</strong></p>' \
             '<ul><li>item</li></ul><a href="https://example.org">link</a>'

      expect(described_class.clean(html)).to eq(html)
    end

    it 'removes Word classes, inline styles and Office tags but keeps their text' do
      html = '<p class="MsoNormal"><span style="font-family: Arial; mso-fareast-font-family: Calibri;">' \
             'Text<o:p></o:p></span></p>'

      expect(described_class.clean(html)).to eq('<p>Text</p>')
    end

    it 'drops event handlers and javascript links' do
      html = '<a href="javascript:x()">bad</a> <a href="https://example.org" onclick="x()">good</a>'

      expect(described_class.clean(html)).to eq('<a>bad</a> <a href="https://example.org">good</a>')
    end

    it 'removes paragraphs left with nothing but whitespace' do
      expect(described_class.clean("<p>&nbsp;</p>\n<p>Text</p>")).to eq('<p>Text</p>')
    end
  end

  describe '.clean_if_html' do
    it 'cleans a value with tags' do
      expect(described_class.clean_if_html('<p class="MsoNormal">Text</p>')).to eq('<p>Text</p>')
    end

    it 'returns plain text unchanged, without escaping it' do
      expect(described_class.clean_if_html('p < 0.05 & more')).to eq('p < 0.05 & more')
    end
  end

  describe '.tinymce_valid_elements' do
    it 'lists the allowed tags and attributes in TinyMCE syntax' do
      expect(described_class.tinymce_valid_elements).to eq('p,br,em,i,strong,b,sup,sub,ul,ol,li,a[href]')
    end
  end

  describe '.html?' do
    it 'is true for a value with tags' do
      expect(described_class.html?('<p>Text</p>')).to be true
    end

    it 'is true for a value that is only a comment' do
      expect(described_class.html?('<!-- [if gte mso 9]><xml></xml><![endif]-->')).to be true
    end

    it 'is false for plain text, even with a less-than sign' do
      expect(described_class.html?('Significant at p < 0.05 & a<b')).to be false
    end
  end
end
