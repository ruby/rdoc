# frozen_string_literal: true

require_relative '../../support/test_case'

return if RUBY_DESCRIPTION =~ /truffleruby/ || RUBY_DESCRIPTION =~ /jruby/

begin
  require 'mini_racer'
rescue LoadError
  return
end

class RDocGeneratorAlikiSearchNavigationTest < Test::Unit::TestCase
  def setup
    @context = MiniRacer::Context.new

    search_navigation_js_path = File.expand_path(
      '../../../../lib/rdoc/generator/template/aliki/js/search_navigation.js',
      __dir__
    )
    @context.eval(File.read(search_navigation_js_path))
    @context.eval(<<~JS)
      var selected = [];
      var navigation = Object.assign({}, SearchNavigation, {
        navigationActive: true,
        current: null,
        select: function(result) { selected.push(result.path); }
      });

      function press(key, modifiers) {
        var prevented = false;
        navigation.onkeydown(Object.assign(
          { key: key, preventDefault: function() { prevented = true; } },
          modifiers
        ));
        return prevented;
      }
    JS
  end

  def teardown
    @context.dispose
  end

  def test_enter_selects_current_result
    @context.eval("navigation.current = { path: 'Hash.html' }")

    assert_equal true, @context.eval("press('Enter')")
    assert_equal ['Hash.html'], @context.eval('selected')
  end

  def test_enter_without_results_does_not_select_or_submit_the_form
    assert_equal true, @context.eval("press('Enter')")
    assert_equal [], @context.eval('selected')
  end

  def test_ctrl_shift_without_results_does_not_select
    @context.eval("press('Shift', { ctrlKey: true, shiftKey: true })")

    assert_equal [], @context.eval('selected')
  end
end
