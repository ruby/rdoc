# frozen_string_literal: true
require_relative 'helper'
begin
  require 'rake'
rescue LoadError
end

class RDocTaskTest < RDoc::TestCase

  def setup
    super

    Rake::Task.clear

    @t = RDoc::Task.new
  end

  def test_clobber_task_description
    assert_equal 'Remove RDoc HTML files', @t.clobber_task_description
  end

  def test_markup_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.markup = "tomdoc"
      end

      assert_equal %w[-o html --markup tomdoc], rdoc_task.option_list
    end
  end

  def test_tasks_creation
    Rake::Task.clear # clear prerequisites in the current directory
    temp_dir do
      RDoc::Task.new
      assert Rake::Task[:rdoc]
      assert Rake::Task[:clobber_rdoc]
      assert Rake::Task[:rerdoc]
      assert Rake::Task[:"rdoc:coverage"]
      assert_equal ["html/created.rid"], Rake::Task[:rdoc].prerequisites
    end
  end

  def test_rdoc_target_needed_when_options_change
    temp_dir do
      Rake::Task.clear
      FileUtils.mkdir_p 'html'
      FileUtils.touch '.rdoc_options', mtime: Time.at(0)
      FileUtils.touch 'html/created.rid', mtime: Time.at(1)

      RDoc::Task.new
      target = Rake::Task['html/created.rid']

      refute target.needed?

      FileUtils.touch '.rdoc_options', mtime: Time.at(2)

      assert target.needed?
    end
  end

  def test_rdoc_target_without_options_file
    temp_dir do
      Rake::Task.clear
      FileUtils.mkdir_p 'html'
      FileUtils.touch 'html/created.rid'

      RDoc::Task.new

      refute Rake::Task['html/created.rid'].needed?
    end
  end

  def test_tasks_creation_with_custom_name_symbol
    rd = RDoc::Task.new(:rdoc_dev)
    assert Rake::Task[:rdoc_dev]
    assert Rake::Task[:clobber_rdoc_dev]
    assert Rake::Task[:rerdoc_dev]
    assert Rake::Task[:"rdoc_dev:coverage"]
    assert_equal :rdoc_dev, rd.name
  end

  def test_tasks_option_parser
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.title = "Test Tasks Option Parser"
        rd.main = "README.md"
        rd.rdoc_files.include("README.md")
        rd.options << "--all"
      end

      assert_equal "Test Tasks Option Parser", rdoc_task.title
      assert_equal "README.md", rdoc_task.main
      assert rdoc_task.rdoc_files.include?("README.md")
      assert rdoc_task.options.include?("--all")

      args = %w[--all -o html --main README.md] << "--title" << "Test Tasks Option Parser" << "README.md"
      assert_equal args, rdoc_task.option_list + rdoc_task.rdoc_files
    end
  end

  def test_generator_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.generator = "ri"
      end

      assert_equal %w[-o html -f ri], rdoc_task.option_list
    end
  end

  def test_main_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.main = "README.md"
      end

      assert_equal %w[-o html --main README.md], rdoc_task.option_list
    end
  end

  def test_output_dir_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.rdoc_dir = "zomg"
      end

      assert_equal %w[-o zomg], rdoc_task.option_list
    end
  end

  def test_rdoc_task_description
    assert_equal 'Build RDoc HTML files', @t.rdoc_task_description
  end

  def test_rerdoc_task_description
    assert_equal 'Rebuild RDoc HTML files', @t.rerdoc_task_description
  end

  def test_coverage_task_description
    assert_equal 'Print RDoc coverage report', @t.coverage_task_description
  end

  def test_tasks_creation_with_custom_name_string
    rd = RDoc::Task.new("rdoc_dev")
    assert Rake::Task[:rdoc_dev]
    assert Rake::Task[:clobber_rdoc_dev]
    assert Rake::Task[:rerdoc_dev]
    assert Rake::Task[:"rdoc_dev:coverage"]
    assert_equal "rdoc_dev", rd.name
  end

  def test_tasks_creation_with_custom_name_hash
    options = {
      :rdoc => "rdoc",
      :clobber_rdoc => "rdoc:clean",
      :rerdoc => "rdoc:force"
    }

    Rake::Task.clear

    rd = RDoc::Task.new(options)
    assert Rake::Task[:"rdoc"]
    assert Rake::Task[:"rdoc:clean"]
    assert Rake::Task[:"rdoc:force"]
    assert Rake::Task[:"rdoc:coverage"]
    assert_raise(RuntimeError) { Rake::Task[:clobber_rdoc] }
    assert_equal options, rd.name
  end

  def test_tasks_creation_with_custom_name_hash_will_use_default_if_an_option_isnt_given
    RDoc::Task.new(:clobber_rdoc => "rdoc:clean")
    assert Rake::Task[:rdoc]
    assert Rake::Task[:"rdoc:clean"]
    assert Rake::Task[:rerdoc]
    assert Rake::Task[:"rdoc:coverage"]
  end

  def test_tasks_creation_with_custom_name_hash_raises_exception_if_invalid_option_given
    assert_raise(ArgumentError) do
      RDoc::Task.new(:foo => "bar")
    end

    begin
      RDoc::Task.new(:foo => "bar")
    rescue ArgumentError => e
      assert_match(/foo/, e.message)
    end
  end

  def test_template_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.template = "foo"
      end

      assert_equal %w[-o html -T foo], rdoc_task.option_list
    end
  end

  def test_title_option
    temp_dir do
      rdoc_task = RDoc::Task.new do |rd|
        rd.title = "Test Title Option"
      end

      assert_equal %w[-o html] << "--title" << "Test Title Option", rdoc_task.option_list
    end
  end

  def test_loaded_options
    temp_dir do
      File.write('.rdoc_options', <<END_YAML)
op_dir: dir1
main_page: page1
title: title1
END_YAML

      rdoc_task = RDoc::Task.new
      assert_equal %w[-o dir1 --main page1 --title title1], rdoc_task.option_list
    end
  end

end if defined?(Rake::Task)
