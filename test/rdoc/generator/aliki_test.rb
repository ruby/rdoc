# frozen_string_literal: true
require_relative '../helper'

class RDocGeneratorAlikiTest < RDoc::TestCase

  def setup
    super

    @lib_dir = "#{@pwd}/lib"
    $LOAD_PATH.unshift @lib_dir

    @options = RDoc::Options.new
    @options.option_parser = OptionParser.new

    @tmpdir = File.join Dir.tmpdir, "test_rdoc_generator_aliki_#{$$}"
    FileUtils.mkdir_p @tmpdir
    Dir.chdir @tmpdir
    @options.op_dir = @tmpdir
    @options.generator = RDoc::Generator::Aliki

    $LOAD_PATH.each do |path|
      aliki_dir = File.join path, 'rdoc/generator/template/aliki/'
      next unless File.directory? aliki_dir
      @options.template_dir = aliki_dir
      break
    end

    @rdoc.options = @options

    @g = @options.generator.new @store, @options
    @rdoc.generator = @g

    @top_level = @store.add_file 'file.rb'
    @top_level.parser = RDoc::Parser::Ruby
    @klass = @top_level.add_class RDoc::NormalClass, 'Klass'

    @alias_constant = RDoc::Constant.new 'A', nil, ''
    @alias_constant.record_location @top_level

    @top_level.add_constant @alias_constant

    @klass.add_module_alias @klass, @alias_constant, @top_level

    @meth = RDoc::AnyMethod.new 'method'
    @meth_with_html_tag_yield = RDoc::AnyMethod.new 'method_with_html_tag_yield'
    @meth_with_html_tag_yield.block_params = '%<<script>alert("atui")</script>>, yield_arg'

    @klass.add_method @meth
    @klass.add_method @meth_with_html_tag_yield

    @store.complete :private
  end

  def teardown
    super

    $LOAD_PATH.shift
    Dir.chdir @pwd
    FileUtils.rm_rf @tmpdir
  end

  def test_generate_does_not_warn_about_darkfish_deprecation
    _, err = capture_output do
      @g.generate
    end

    assert_empty err
  end

  def test_inheritance_and_template_dir
    assert_kind_of RDoc::Generator::Darkfish, @g
    assert_match %r{/template/aliki\z}, @g.template_dir.to_s
  end

  def test_aliased_classes_full_name
    @g.generate

    assert_equal(%w[Klass Klass::A Object], @g.classes.map(&:full_name).sort)
  end

  def test_class_section_heading_levels
    @klass.add_constant RDoc::Constant.new('DEFAULT', '1', '')
    @klass.add_attribute RDoc::Attr.new('default_attr', 'R', '')

    @klass.set_current_section 'Utilities', nil
    @klass.add_constant RDoc::Constant.new('NAMED', '2', '')
    @klass.add_attribute RDoc::Attr.new('named_attr', 'R', '')
    @klass.add_method RDoc::AnyMethod.new('named_method')

    @g.generate

    content = File.binread('Klass.html')

    assert_include content, '<h2 id="untitled-constants">'
    assert_include content, '<h2 id="untitled-attributes">'
    assert_include content, '<h2 id="public-instance-untitled-methods">'
    assert_include content, '<h2 id="utilities">'
    assert_include content, '<h3 id="utilities-constants">'
    assert_include content, '<h3 id="utilities-attributes">'
    assert_include content, '<h3 id="public-instance-utilities-methods">'
  end

  def test_constant_anchors_clear_sticky_header
    @klass.add_constant RDoc::Constant.new('FOO', '1', '')

    @g.generate

    content = File.binread('Klass.html')

    # .anchor-link:target carries the scroll-margin-top that offsets the header
    assert_include content, '<dt id="FOO" class="anchor-link">FOO</dt>'
  end

  def test_write_style_sheet_copies_css_and_js_only
    @g.generate

    # Aliki should have these assets
    assert_file 'css/rdoc.css'
    assert_file 'js/aliki.js'
    assert_file 'js/navigation.js'
    assert_file 'js/search_controller.js'
    assert_file 'js/search_navigation.js'
    assert_file 'js/search_ranker.js'
    assert_file 'js/theme-toggle.js'
    assert_file 'js/c_highlighter.js'

    # Aliki should NOT have fonts (unlike Darkfish)
    refute File.exist?('css/fonts.css'), 'Aliki should not copy fonts.css'
    refute File.exist?('fonts'), 'Aliki should not copy fonts directory'
  end

  # Aliki-specific: verify version query strings on asset references
  def test_asset_version_query_strings
    @g.generate

    content = File.binread('index.html')

    # CSS should have version query string
    assert_match %r{css/rdoc\.css\?v=#{Regexp.escape(RDoc::VERSION)}}, content

    # JS files should have version query strings
    assert_match %r{js/aliki\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
    assert_match %r{js/search_controller\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
    assert_match %r{js/search_navigation\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
    assert_match %r{js/search_ranker\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
    assert_match %r{js/search_data\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
    assert_match %r{js/theme-toggle\.js\?v=#{Regexp.escape(RDoc::VERSION)}}, content
  end

  def test_open_graph_meta_tags_for_index
    @options.title = "My Ruby Project"
    @g.generate

    content = File.binread('index.html')

    assert_match %r{<meta property="og:type" content="website">}, content
    assert_match %r{<meta property="og:title" content="My Ruby Project">}, content
    assert_match %r{<meta\s+property="og:description"\s+content="API documentation for My Ruby Project}m, content
  end

  def test_open_graph_meta_tags_for_class
    top_level = @store.add_file 'file.rb'
    top_level.add_class @klass.class, @klass.name
    @klass.add_comment "A useful class for doing things.", top_level

    @g.generate

    content = File.binread('Klass.html')

    assert_match %r{<meta property="og:title" content=}, content
    assert_match %r{<meta property="og:description" content="A useful class for doing things\.">}, content
  end

  # Aliki-specific: Twitter meta tags
  def test_twitter_meta_tags_for_index
    @options.title = "My Ruby Project"
    @g.generate

    content = File.binread('index.html')

    assert_match %r{<meta name="twitter:card" content="summary">}, content
    assert_match %r{<meta name="twitter:title" content="My Ruby Project">}, content
    assert_match %r{<meta\s+name="twitter:description"\s+content="API documentation for My Ruby Project}m, content
  end

  def test_twitter_meta_tags_for_class
    top_level = @store.add_file 'file.rb'
    top_level.add_class @klass.class, @klass.name
    @klass.add_comment "A useful class for doing things.", top_level

    @g.generate

    content = File.binread('Klass.html')

    assert_match %r{<meta name="twitter:card" content="summary">}, content
    assert_match %r{<meta name="twitter:description" content="A useful class for doing things\.">}, content
  end

  def test_meta_tags_multiline_format
    top_level = @store.add_file 'file.rb'
    top_level.add_class @klass.class, @klass.name
    inner = @klass.add_class RDoc::NormalClass, 'Inner'
    inner.add_comment "This is a normal class.", top_level

    @g.generate

    content = File.binread('Klass/Inner.html')

    # Aliki formats meta tags across multiple lines
    assert_match %r{name="keywords"\s+content="ruby,class,Klass::Inner"}m, content
    assert_match %r{name="description"\s+content="class Klass::Inner: This is a normal class\."}m, content
  end

  def test_template_stylesheets_with_version
    css = Tempfile.create(%W[custom .css], Dir.mktmpdir('tmp', '.'))
    File.write(css, '')
    css.close
    base = File.basename(css)

    @options.template_stylesheets << css

    @g.generate

    assert_file base
    # Aliki includes version in query string for custom stylesheets too
    assert_match %r{href="\./#{Regexp.escape(base)}\?v=#{Regexp.escape(RDoc::VERSION)}"}, File.binread('index.html')
  end

  def test_generated_method_with_html_tag_yield_escapes_xss
    top_level = @store.add_file 'file.rb'
    top_level.add_class @klass.class, @klass.name

    @g.generate

    content = File.binread('Klass.html')

    # Script tags in yield params should be escaped
    assert_match %r{%&lt;&lt;script&gt;alert\(&quot;atui&quot;\)&lt;/script&gt;&gt;}, content
    refute_match %r{<script>alert\("atui"\)</script>}, content
  end

  def test_title_escape_prevents_xss
    @options.title = '<script>alert("xss")</script>'
    @g.generate

    content = File.binread('index.html')

    # Title should be HTML escaped
    assert_match %r{<title>&lt;script&gt;alert\(&quot;xss&quot;\)&lt;/script&gt;</title>}, content
    refute_match %r{<title><script>alert}, content
  end

  def test_generate
    @klass.add_class RDoc::NormalClass, 'Inner'
    @klass.add_comment "Test class documentation", @top_level
    @store.add_file('README.md').parser = RDoc::Parser::Simple

    @g.generate

    # Core HTML files
    assert_file 'index.html'
    assert_file 'Klass.html'
    assert_file 'Klass/Inner.html'

    # Aliki assets
    assert_file 'js/search_data.js'
    assert_file 'css/rdoc.css'
    assert_file 'js/aliki.js'

    # Verify HTML structure
    index = File.binread('index.html')
    assert_match %r{<html lang="en">}, index
    assert_match %r{<body role="document"}, index
    assert_match %r{<nav id="sidebar-navigation" role="navigation" hidden>}, index
    assert_match %r{<aside id="table-of-contents" class="table-of-contents"}, index
    assert_match %r{<main role="main">}, index
    assert_includes File.binread('Klass.html'), 'href="./README_md.html"'
    assert_includes File.binread('Klass/Inner.html'), 'href="../README_md.html"'
  end

  def test_generate_class_files_reuses_pages_sidebar_by_prefix
    @store.add_file('README.md').parser = RDoc::Parser::Simple
    other = @top_level.add_class RDoc::NormalClass, 'Other'
    @klass.add_class RDoc::NormalClass, 'Inner'
    other.add_class RDoc::NormalClass, 'Inner'
    @g.setup

    sidebar_renders = 0
    @g.define_singleton_method(:render) do |file_name|
      sidebar_renders += 1 if file_name == '_sidebar_pages.rhtml'
      super(file_name)
    end

    @g.generate_class_files

    assert_equal 2, sidebar_renders
    assert_includes File.binread('Klass.html'), 'href="./README_md.html"'
    assert_includes File.binread('Other.html'), 'href="./README_md.html"'
    assert_includes File.binread('Klass/Inner.html'), 'href="../README_md.html"'
    assert_includes File.binread('Other/Inner.html'), 'href="../README_md.html"'
  end

  def test_generate_class_after_failed_batch_renders_fresh_pages_sidebar
    @klass.add_class RDoc::NormalClass, 'Inner'
    @store.add_file('README.md').parser = RDoc::Parser::Simple
    FileUtils.mkdir_p 'Klass/Inner.html'

    assert_raise(RDoc::Error) { @g.generate }
    assert_includes File.binread('Klass.html'), 'href="./README_md.html"'

    @options.main_page = 'README.md'
    @g.generate_class @klass

    refute_includes File.binread('Klass.html'), 'href="./README_md.html"'
  end

  def test_generate_method_source_ids_distinguish_class_and_instance_methods
    klass = @top_level.add_class RDoc::NormalClass, 'Twins'

    [true, false].each do |singleton|
      meth = RDoc::AnyMethod.new 'parse', singleton: singleton
      meth.collect_tokens(:ruby)
      meth.add_token({ line_no: 1, char_no: 0, kind: :on_ident, text: 'parse' })
      meth.record_location @top_level
      klass.add_method meth
    end

    @store.complete :private
    @g.generate

    content = File.binread('Twins.html')

    assert_include content, 'id="method-c-parse-source"'
    assert_include content, 'id="method-i-parse-source"'

    ids = content.scan(/\sid="([^"]*)"/).flatten
    assert_empty ids.tally.select { |_, count| count > 1 }.keys
  end

  def test_generate_no_duplicate_legacy_anchor_ids
    fatal = @top_level.add_class RDoc::NormalClass, 'fatal'
    fatal.add_comment "Fatal error", @top_level
    fatal.add_section 'foo', comment('Foo section', @top_level)
    @store.complete :private

    @g.generate

    html = File.binread('fatal.html')
    ids = html.scan(/\bid="([^"]+)"/).flatten
    assert_include ids, 'class-fatal'
    assert_include ids, 'foo'
    assert_equal [], ids.select { |id| ids.count(id) > 1 }.uniq
  end

  def test_shared_class_navigation
    @klass.add_class RDoc::NormalClass, 'Inner'
    @g.generate

    data = JSON.parse(File.read('js/search_data.js').delete_prefix('var search_data = ').delete_suffix(';'))['index']
    assert_include data.map { |entry| entry['full_name'] }, 'Klass::Inner'

    page = File.read('Klass/Inner.html')
    assert_include page, '<ul id="namespace-navigation" class="link-list nav-list"></ul>'
    assert_include page, '../js/search_data.js?v='
    sidebar = page[/<div id="classindex-section".*?<\/nav>/m]
    assert_not_include sidebar, '<a href="../Klass.html">Klass</a>'
  end

  def test_navigation_preserves_hidden_namespace_and_omits_hidden_leaf
    @klass = @top_level.add_class RDoc::NormalClass, 'HiddenRoot'
    inner = @klass.add_class RDoc::NormalClass, 'Inner'
    leaf = inner.add_class RDoc::NormalClass, 'Leaf'
    hidden = @klass.add_class RDoc::NormalClass, 'Hidden'
    hidden.document_self = false
    inner.document_self = false
    @klass.document_self = false

    data = @g.build_search_index
    names = data.map { |entry| entry[:full_name] }
    assert_include names, leaf.full_name
    assert_not_include names, @klass.full_name
    assert_not_include names, inner.full_name
    assert_not_include names, hidden.full_name
  end

  def test_canonical_url
    @klass.add_class RDoc::NormalClass, 'Inner'
    @store.options.canonical_root = @options.canonical_root = "https://example.com/docs/"
    @g.generate

    index_content = File.binread('index.html')
    assert_include index_content, '<link rel="canonical" href="https://example.com/docs/">'

    # Open Graph should also include canonical URL
    assert_match %r{<meta property="og:url" content="https://example\.com/docs/">}, index_content

    inner_content = File.binread('Klass/Inner.html')
    assert_include inner_content, '<link rel="canonical" href="https://example.com/docs/Klass/Inner.html">'
  end

  def test_dry_run_creates_no_files
    @g.dry_run = true

    @g.generate

    refute_file 'index.html'
    refute_file 'css/rdoc.css'
    refute_file 'js/aliki.js'
  end

  # Test locale affects html lang attribute
  def test_html_lang_from_locale
    @options.locale = RDoc::I18n::Locale.new 'ja'
    @g.generate

    content = File.binread('index.html')
    assert_include content, '<html lang="ja">'
  end

  def test_generate_with_non_utf8_default_external_encoding
    original_encoding = Encoding.default_external
    begin
      Encoding.default_external = Encoding::US_ASCII
      @g.generate
    ensure
      Encoding.default_external = original_encoding
    end

    assert_file 'index.html'

    content = File.read('index.html', encoding: Encoding::UTF_8)
    assert content.valid_encoding?, 'index.html should be valid UTF-8'
    refute content.ascii_only?, 'non-ASCII characters in the template should be kept'
  end
end
