# app/renderers/department_attribute_renderer.rb
# Hyrax::Renderers::AttributeRenderer
# CurationConcerns::Renderers::AttributeRenderer
class AbstractAttributeRenderer < Hyrax::Renderers::AttributeRenderer
  # Abstracts are saved as HTML from the editor. Cleaning every value, not just ones that
  # look like HTML, escapes a < in plain text and keeps anything else from running.
  def attribute_value_to_html(value)
    Scholar::HtmlCleaner.clean(value).html_safe
  end
end
