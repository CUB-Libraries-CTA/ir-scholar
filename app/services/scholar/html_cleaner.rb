# frozen_string_literal: true

module Scholar
  # Reduces HTML saved from the rich text editor to the tags that carry meaning.
  #
  # Pasting from Word saves its document settings and styles inside conditional comments,
  # plus Mso classes and mso-* styles on every element. The page hides them, but they're
  # indexed as words and can make a value too big for Solr (see OversizedValueReport).
  class HtmlCleaner
    ALLOWED_TAGS = %w[p br em i strong b sup sub ul ol li a].freeze
    ALLOWED_ATTRIBUTES = %w[href].freeze

    # A tag or a comment; a bare < as in "p < 0.05" doesn't count
    HTML_PATTERN = %r{<(/?[a-zA-Z][^<>]*|!--.*?--)>}m.freeze

    def self.html?(value)
      value.to_s.match?(HTML_PATTERN)
    end

    # For saving: cleaning plain text would escape its < and &, so it's left as it is
    def self.clean_if_html(value)
      html?(value) ? clean(value) : value
    end

    # The same allowlist for the abstract editor (app/views/records/edit_fields/_abstract.html.erb)
    def self.tinymce_valid_elements
      ALLOWED_TAGS.map { |tag| tag == 'a' ? "a[#{ALLOWED_ATTRIBUTES.join('|')}]" : tag }.join(',')
    end

    def self.clean(html)
      # The sanitizer keeps the text of tags it removes, so drop these with their contents first
      fragment = Loofah.fragment(html)
      fragment.xpath('.//comment() | .//style | .//script | .//xml').each(&:remove)
      sanitized = Rails::Html::SafeListSanitizer.new.sanitize(fragment.to_html, tags: ALLOWED_TAGS,
                                                                                attributes: ALLOWED_ATTRIBUTES)
      fragment = Loofah.fragment(sanitized)
      fragment.css('p').each { |p| p.remove if p.text.gsub(/[[:space:]]/, '').empty? }
      fragment.to_html.strip
    end
  end
end
