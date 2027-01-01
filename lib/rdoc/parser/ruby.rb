# frozen_string_literal: true

require 'prism'
require_relative '../rbs_helper'

module RDoc
  class Parser
    # Parse and collect document from Ruby source code.

    ##
    # Extracts code elements from a source file returning a TopLevel object
    # containing the constituent file elements.
    #
    # RubyParser understands how to document:
    # * classes
    # * modules
    # * methods
    # * constants
    # * aliases
    # * private, public, protected
    # * private_class_method, public_class_method
    # * private_constant, public_constant
    # * module_function
    # * attr, attr_reader, attr_writer, attr_accessor
    # * extra accessors given on the command line
    # * metaprogrammed methods
    # * require
    # * include
    #
    # == Method Arguments
    #
    # The parser extracts the arguments from the method definition.  You can
    # override this with a custom argument definition using the :args: directive:
    #
    #   ##
    #   # This method tries over and over until it is tired
    #
    #   def go_go_go(thing_to_try, tries = 10) # :args: thing_to_try
    #     puts thing_to_try
    #     go_go_go thing_to_try, tries - 1
    #   end
    #
    # If you have a more-complex set of overrides you can use the :call-seq:
    # directive:
    #
    #   ##
    #   # This method can be called with a range or an offset and length
    #   #
    #   # :call-seq:
    #   #   my_method(Range)
    #   #   my_method(offset, length)
    #
    #   def my_method(*args)
    #   end
    #
    # The parser extracts +yield+ expressions from method bodies to gather the
    # yielded argument names.  If your method manually calls a block instead of
    # yielding or you want to override the discovered argument names use
    # the :yields: directive:
    #
    #   ##
    #   # My method is awesome
    #
    #   def my_method(&block) # :yields: happy, times
    #     block.call 1, 2
    #   end
    #
    # == Metaprogrammed Methods
    #
    # To pick up a metaprogrammed method, the parser looks for a comment starting
    # with '##' before a metaprogramming method call:
    #
    #   ##
    #   # This is a meta-programmed method!
    #
    #   add_my_method :meta_method, :arg1, :arg2
    #
    # The parser looks at the first argument to determine the name, in
    # this example, :meta_method.  If a name cannot be found, a warning is printed
    # and 'unknown' is used.
    #
    # You can force the name of a method using the :method: directive:
    #
    #   ##
    #   # :method: some_method!
    #
    # By default, meta-methods are instance methods.  To indicate that a method is
    # a singleton method instead use the :singleton-method: directive:
    #
    #   ##
    #   # :singleton-method:
    #
    # You can also use the :singleton-method: directive with a name:
    #
    #   ##
    #   # :singleton-method: some_method!
    #
    # You can define arguments for metaprogrammed methods via either the
    # \:call-seq:, :arg: or :args: directives.
    #
    # Additionally you can mark a method as an attribute by
    # using :attr:, :attr_reader:, :attr_writer: or :attr_accessor:.  Just like
    # for :method:, the name is optional.
    #
    #   ##
    #   # :attr_reader: my_attr_name
    #
    # == Hidden methods and attributes
    #
    # You can provide documentation for methods that don't appear using
    # the :method:, :singleton-method: and :attr: directives:
    #
    #   ##
    #   # :attr_writer: ghost_writer
    #   # There is an attribute here, but you can't see it!
    #
    #   ##
    #   # :method: ghost_method
    #   # There is a method here, but you can't see it!
    #
    #   ##
    #   # this is a comment for a regular method
    #
    #   def regular_method() end
    #
    # Note that by default, the :method: directive will be ignored if there is a
    # standard rdocable item following it.

    class Ruby < Parser

      parse_files_matching(/\.rbw?$/)

      # Matches an RBS inline type annotation line: #: followed by whitespace
      RBS_SIG_LINE = /\A#:\s/ # :nodoc:

      attr_reader :visibility, :container, :singleton, :in_proc_block

      # Sets the default visibility for methods defined after this point.
      # This ends a bare `module_function` region, as in Ruby.

      def visibility=(visibility)
        @visibility = visibility
        @module_function = false
      end

      # Handles bare `module_function`. Methods defined after this point
      # become private instance methods with public singleton copies.

      def start_module_function
        @visibility = :private
        @module_function = true
      end

      def initialize(top_level, content, options, stats)
        super

        content = handle_tab_width(content)

        @size = 0
        @token_listeners = nil
        content = Encoding.remove_magic_comment content
        @content = content
        @colorizer_context = Parser::RubyColorizer::DeferredContext.new(content)
        @markup = @options.markup
        @track_visibility = :nodoc != @options.visibility
        @encoding = @options.encoding

        @module_nesting = [[top_level, false]]
        @container = top_level
        @visibility = :public
        @module_function = false
        @singleton = false
        @in_proc_block = false
        @doc_state = :startdoc
      end

      # Applies document control directives (:startdoc:, :stopdoc: and :enddoc:)
      # to the current lexical scope. The state is restored when the enclosing
      # class/module scope is closed.

      def apply_document_control_directive(directives)
        directives.each do |directive, (_param, line)|
          case directive
          when 'startdoc', 'stopdoc'
            # :enddoc: cannot be cancelled within the scope, even by :startdoc:
            if @doc_state == :enddoc
              @options.warn "#{@top_level.relative_name}:#{line}: :startdoc: is ignored after :enddoc:" if directive == 'startdoc'
              next
            end
            @doc_state = directive.to_sym
            if directive == 'startdoc' && !@container.ignored?
              # Compatibility: `module Net #:nodoc:` followed by :stopdoc:/:startdoc:
              # regions is a common pattern that expects :startdoc: to make the
              # container documentable again. Containers ignored here were created
              # in a suppressed region and need documentable contents to revive.
              @container.start_doc
              @container.force_documentation = true
            end
          when 'enddoc'
            @doc_state = :enddoc
          end
        end
      end

      # Returns true if code objects at the current position should not be
      # documented, that is, inside a :stopdoc: or :enddoc: region.

      def document_suppressed?
        @track_visibility && @doc_state != :startdoc
      end

      # Makes a container that was created inside a :stopdoc:/:enddoc: region
      # (thus ignored) documentable again when it receives documentable contents
      # outside the region, possibly from another file.

      def mark_container_documentable(container)
        return if container.received_nodoc || !container.ignored?
        record_location(container)
        container.start_doc
        mark_container_documentable(container.parent) if container.parent.is_a?(ClassModule)
      end

      # Suppress `extend` and `include` within block
      # because they might be a metaprogramming block
      # example: `Module.new { include M }` `M.module_eval { include N }`

      def with_in_proc_block
        in_proc_block = @in_proc_block
        @in_proc_block = true
        yield
        @in_proc_block = in_proc_block
      end

      # Dive into another container

      def with_container(container, singleton: false)
        old_container = @container
        old_visibility = @visibility
        old_module_function = @module_function
        old_singleton = @singleton
        old_in_proc_block = @in_proc_block
        old_doc_state = @doc_state
        @visibility = :public
        @module_function = false
        @container = container
        @singleton = singleton
        @in_proc_block = false
        @module_nesting.push([container, singleton])
        yield container
      ensure
        @container = old_container
        @visibility = old_visibility
        @module_function = old_module_function
        @singleton = old_singleton
        @in_proc_block = old_in_proc_block
        @doc_state = old_doc_state
        @module_nesting.pop
      end

      # Records the location of this +container+ in the file for this parser and
      # adds it to the list of classes and modules in the file.

      def record_location(container) # :nodoc:
        case container
        when ClassModule
          @top_level.add_to_classes_or_modules container
        end

        container.record_location @top_level
      end

      # Scans this Ruby file for Ruby constructs

      def scan
        @lines = @content.lines
        result = Prism.parse(@content)
        @program_node = result.value
        @line_nodes = {}
        prepare_line_nodes(@program_node)
        prepare_comments(result.comments)
        return if @top_level.done_documenting

        @first_non_meta_comment_start_line = nil
        if (_line_no, start_line = @unprocessed_comments.first)
          @first_non_meta_comment_start_line = start_line if start_line < @program_node.location.start_line
        end

        @program_node.accept(RDocVisitor.new(self, @top_level, @store))
        process_comments_until(@lines.size + 1)
      end

      def should_document?(code_object) # :nodoc:
        return true unless @track_visibility
        return false if code_object.parent&.document_children == false
        code_object.document_self
      end

      # Assign AST node to a line.
      # This is used to show meta-method source code in the documentation.

      def prepare_line_nodes(node) # :nodoc:
        case node
        when Prism::CallNode, Prism::DefNode
          @line_nodes[node.location.start_line] ||= node
        end
        node.compact_child_nodes.each do |child|
          prepare_line_nodes(child)
        end
      end

      # Prepares comments for processing. Comments are grouped into consecutive.
      # Consecutive comment is linked to the next non-blank line.
      #
      # Example:
      #   01| class A # modifier comment 1
      #   02|   def foo; end # modifier comment 2
      #   03|
      #   04|   # consecutive comment 1 start_line: 4
      #   05|   # consecutive comment 1 linked to line: 7
      #   06|
      #   07|   # consecutive comment 2 start_line: 7
      #   08|   # consecutive comment 2 linked to line: 10
      #   09|
      #   10|   def bar; end # consecutive comment 2 linked to this line
      #   11| end

      def prepare_comments(comments)
        current = []
        consecutive_comments = [current]
        @modifier_comments = {}
        comments.each do |comment|
          if comment.is_a? Prism::EmbDocComment
            consecutive_comments << [comment] << (current = [])
          elsif comment.location.start_line_slice.match?(/\S/)
            text = comment.slice
            text = Encoding.change_encoding(text, @encoding) if @encoding
            @modifier_comments[comment.location.start_line] = text
          elsif current.empty? || current.last.location.end_line + 1 == comment.location.start_line
            current << comment
          else
            consecutive_comments << (current = [comment])
          end
        end
        consecutive_comments.reject!(&:empty?)

        # Example: line_no = 5, start_line = 2, comment_text = "# comment_start_line\n# comment\n"
        # 1| class A
        # 2|   # comment_start_line
        # 3|   # comment
        # 4|
        # 5|   def f; end # comment linked to this line
        # 6| end
        @unprocessed_comments = consecutive_comments.map! do |comments|
          start_line = comments.first.location.start_line
          line_no = comments.last.location.end_line + (comments.last.location.end_column == 0 ? 0 : 1)
          texts = comments.map do |c|
            c.is_a?(Prism::EmbDocComment) ? c.slice.lines[1...-1].join : c.slice
          end
          text = texts.join("\n")
          text = Encoding.change_encoding(text, @encoding) if @encoding
          line_no += 1 while @lines[line_no - 1]&.match?(/\A\s*$/)
          [line_no, start_line, text]
        end

        # The first comment is special. It defines markup for the rest of the comments.
        _, first_comment_start_line, first_comment_text = @unprocessed_comments.first
        if first_comment_text && @lines[0...first_comment_start_line - 1].all? { |l| l.match?(/\A\s*$/) }
          _text, directives = @preprocess.parse_comment(first_comment_text, first_comment_start_line, :ruby)
          markup, = directives['markup']
          @markup = markup.downcase if markup
        end
      end

      # Creates an RDoc::Method on +container+ from +comment+ if there is a
      # Signature section in the comment

      def parse_comment_tomdoc(container, comment, line_no, start_line)
        return if document_suppressed?
        return unless signature = TomDoc.signature(comment)

        name, = signature.split %r%[ \(]%, 2

        meth = AnyMethod.new name
        record_location(meth)
        meth.line = start_line
        meth.call_seq = signature
        return unless meth.name

        node = @line_nodes[line_no]
        token_stream_loader = @colorizer_context.token_stream_loader(node.node_id) if node
        meth.start_collecting_tokens(:ruby, loader: token_stream_loader)

        container.add_method meth
        meth.comment = comment
        @stats.add_method meth
      end

      def has_modifier_nodoc?(line_no) # :nodoc:
        @modifier_comments[line_no]&.match?(/\A#\s*:nodoc:/)
      end

      def handle_modifier_directive(code_object, line_no) # :nodoc:
        if (comment_text = @modifier_comments[line_no])
          _text, directives = @preprocess.parse_comment(comment_text, line_no, :ruby)
          handle_code_object_directives(code_object, directives)
        end
      end

      def call_node_name_arguments(call_node) # :nodoc:
        return unless arguments_node = call_node.arguments
        names = arguments_node.arguments.filter_map { |arg| argument_name(arg) }
        names unless names.empty?
      end

      def call_node_name_argument(call_node) # :nodoc:
        return unless call_node.arguments
        argument_name(call_node.arguments.arguments.first)
      end

      def argument_name(argument_node) # :nodoc:
        case argument_node
        when Prism::SymbolNode
          argument_node.value
        when Prism::StringNode
          argument_node.unescaped
        end
      end

      # Handles meta method comments

      def handle_meta_method_comment(comment, directives, node)
        apply_document_control_directive(directives)
        handle_code_object_directives(@container, directives)
        is_call_node = node.is_a?(Prism::CallNode)
        singleton_method = false
        visibility = @visibility
        attributes = rw = line_no = method_name = nil
        directives.each do |directive, (param, line)|
          case directive
          when 'attr', 'attr_reader', 'attr_writer', 'attr_accessor'
            attributes = [param] if param
            attributes ||= call_node_name_arguments(node) || [] if is_call_node
            rw = directive == 'attr_writer' ? 'W' : directive == 'attr_accessor' ? 'RW' : 'R'
          when 'method'
            method_name = param if param
            line_no = line
          when 'singleton-method'
            method_name = param if param
            line_no = line
            singleton_method = true
            visibility = :public
          end
        end

        return if document_suppressed?

        if attributes
          attributes.each do |attr|
            a = Attr.new(attr, rw, comment, singleton: @singleton)
            a.store = @store
            a.line = line_no
            a.visibility = visibility
            record_location(a)
            @container.add_attribute(a)
            mark_container_documentable(@container)
          end
        elsif line_no || node
          method_name ||= call_node_name_argument(node) if is_call_node
          line_no = node.location.start_line if node
          internal_add_method(
            method_name,
            @container,
            comment: comment,
            directives: directives,
            line_no: line_no,
            visibility: visibility,
            singleton: @singleton || singleton_method,
            params: nil,
            calls_super: false,
            block_params: nil,
            node_id: node&.node_id,
          )
        end
      end

      INVALID_GHOST_METHOD_ACCEPT_DIRECTIVE_LIST = %w[
        method singleton-method attr attr_reader attr_writer attr_accessor
      ].freeze
      private_constant :INVALID_GHOST_METHOD_ACCEPT_DIRECTIVE_LIST

      def normal_comment_treat_as_ghost_method_for_now?(directives, line_no) # :nodoc:
        # Meta method comment should start with `##` but some comments does not follow this rule.
        # For now, RDoc accepts them as a meta method comment if there is no node linked to it.
        !@line_nodes[line_no] && INVALID_GHOST_METHOD_ACCEPT_DIRECTIVE_LIST.any? { |directive| directives.has_key?(directive) }
      end

      def handle_standalone_consecutive_comment_directive(comment, directives, start_with_sharp_sharp, line_no, start_line) # :nodoc:
        if start_with_sharp_sharp && start_line != @first_non_meta_comment_start_line
          node = @line_nodes[line_no]
          handle_meta_method_comment(comment, directives, node)
        elsif normal_comment_treat_as_ghost_method_for_now?(directives, line_no) && start_line != @first_non_meta_comment_start_line
          handle_meta_method_comment(comment, directives, nil)
        else
          apply_document_control_directive(directives)
          handle_code_object_directives(@container, directives)
        end
      end

      # Processes consecutive comments that were not linked to any documentable code until the given line number

      def process_comments_until(line_no_until)
        while !@unprocessed_comments.empty? && @unprocessed_comments.first[0] <= line_no_until
          line_no, start_line, text = @unprocessed_comments.shift
          if @markup == 'tomdoc'
            comment = Comment.new(text, @top_level, :ruby)
            comment.format = 'tomdoc'
            parse_comment_tomdoc(@container, comment, line_no, start_line)
            @preprocess.run_post_processes(comment, @container)
          elsif (comment_text, directives = parse_comment_text_to_directives(text, start_line))
            handle_standalone_consecutive_comment_directive(comment_text, directives, text.start_with?(/#\#$/), line_no, start_line)
          end
        end
      end

      # Skips all undocumentable consecutive comments until the given line number.
      # Undocumentable comments are comments written inside `def` or inside undocumentable class/module

      def skip_comments_until(line_no_until)
        while !@unprocessed_comments.empty? && @unprocessed_comments.first[0] <= line_no_until
          @unprocessed_comments.shift
        end
      end

      # Returns consecutive comment linked to the given line number

      def consecutive_comment(line_no)
        return unless @unprocessed_comments.first&.first == line_no
        _line_no, start_line, text = @unprocessed_comments.shift
        parse_comment_text_to_directives(text, start_line)
      end

      # Parses comment text and returns +[RDoc::Comment, directives, type_signature_lines]+,
      # or +nil+ if the comment is a section header (which has no associated code
      # object).

      def parse_comment_text_to_directives(comment_text, start_line) # :nodoc:
        type_signature_lines = extract_type_signature!(comment_text, start_line)
        comment_text, directives = @preprocess.parse_comment(comment_text, start_line, :ruby)
        comment = Comment.new(comment_text, @top_level, :ruby)
        comment.normalized = true
        comment.line = start_line
        markup, = directives['markup']
        comment.format = markup&.downcase || @markup
        if (section, directive_line = directives['section'])
          # If comment has :section:, it is not a documentable comment for a code object
          comment.text = extract_section_comment(comment_text, directive_line - start_line)
          @container.set_current_section(section, comment)
          return
        end
        @preprocess.run_post_processes(comment, @container)
        [comment, directives, type_signature_lines]
      end

      # Extracts the comment for this section from the normalized comment block.
      # Removes all lines before the line that contains :section:
      # If the comment also ends with the same content, remove it as well

      def extract_section_comment(comment_text, prefix_line_count) # :nodoc:
        prefix = comment_text.lines[0...prefix_line_count].join
        comment_text.delete_prefix!(prefix)
        # Comment is already normalized and doesn't end with a newline
        comment_text.delete_suffix!(prefix.chomp)
        comment_text
      end

      # Handles `public :foo, :bar` `private :foo, :bar` and `protected :foo, :bar`

      def change_method_visibility(names, visibility, singleton: @singleton)
        new_methods = []
        @container.methods_matching(names, singleton) do |m|
          if m.parent != @container
            # A copy of an ancestor's method must not be documented
            # in a :stopdoc:/:enddoc: region
            next if document_suppressed?
            m = m.dup
            record_location(m)
            new_methods << m
          else
            m.visibility = visibility
          end
        end
        new_methods.each do |method|
          method.visibility = visibility
          case method
          when AnyMethod
            @container.add_method(method)
          when Attr
            @container.add_attribute(method)
          end
        end
      end

      # Handles `module_function :foo, :bar`

      def change_method_to_module_function(names)
        @container.set_visibility_for(names, :private, false)
        # In a :stopdoc:/:enddoc: region, the visibility of instance methods still
        # changes but the singleton method copies must not be documented
        return if document_suppressed?

        @container.methods_matching(names) { |method| add_module_function_copy(method) }
      end

    private def add_module_function_copy(method) # :nodoc:
      method = method.dup
      record_location(method)
      method.singleton = true
      method.visibility = :public
      case method
      when AnyMethod
        @container.add_method(method)
      when Attr
        @container.add_attribute(method)
      end
    end

      def handle_code_object_directives(code_object, directives) # :nodoc:
        directives.each do |directive, (param)|
          # startdoc/stopdoc/enddoc are handled by apply_document_control_directive.
          # They control the lexical scope of the parser, not the code object.
          next if directive == 'startdoc' || directive == 'stopdoc' || directive == 'enddoc'
          @preprocess.handle_directive('', directive, param, code_object)
        end
      end

      # Handles `alias foo bar` and `alias_method :foo, :bar`

      def add_alias_method(old_name, new_name, line_no)
        comment, directives = consecutive_comment(line_no)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        return if document_suppressed?

        a = Alias.new(old_name, new_name, comment, singleton: @singleton)
        handle_modifier_directive(a, line_no)
        a.store = @store
        a.line = line_no
        record_location(a)
        if should_document?(a)
          mark_container_documentable(@container)
          @container.add_alias(a)
        end
      end

      # Handles `attr :a, :b`, `attr_reader :a, :b`, `attr_writer :a, :b` and `attr_accessor :a, :b`

      def add_attributes(names, rw, line_no, line_no_end)
        comment, directives, _ = consecutive_comment(line_no)
        type_signature_lines = modifier_type_signatures(line_no_end)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        return if document_suppressed?
        return unless @container.document_children

        names.each do |symbol|
          a = Attr.new(symbol.to_s, rw, comment, singleton: @singleton)
          a.store = @store
          a.line = line_no
          a.type_signature_lines = type_signature_lines
          a.visibility = visibility
          record_location(a)
          handle_modifier_directive(a, line_no)
          if should_document?(a)
            @container.add_attribute(a)
            mark_container_documentable(@container)
          end
        end
      end

      # Adds includes/extends. Module name is resolved to full before adding.

      def add_includes_extends(names, rdoc_class, line_no) # :nodoc:
        comment, directives = consecutive_comment(line_no)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        return if document_suppressed?

        mark_container_documentable(@container)
        names.each do |name|
          resolved_name = resolve_constant_path(name)
          ie = @container.add(rdoc_class, resolved_name || name, '')
          ie.store = @store
          ie.line = line_no
          ie.comment = comment
          record_location(ie)
        end
      end

      # Handle `include Foo, Bar`

      def add_includes(names, line_no) # :nodoc:
        add_includes_extends(names, Include, line_no)
      end

      # Handle `extend Foo, Bar`

      def add_extends(names, line_no) # :nodoc:
        add_includes_extends(names, Extend, line_no)
      end

      # Adds a method defined by `def` syntax

      def add_method(method_name, receiver_name:, receiver_fallback_type:, visibility:, singleton:, params:, calls_super:, block_params:, node_id:, start_line:, args_end_line:, end_line:)
        comment, directives, type_signature_lines = consecutive_comment(start_line)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        # Resolve receiver after applying directives so that a namespace created
        # here is marked as ignored when the comment starts a :stopdoc: region
        receiver = receiver_name ? find_or_create_lexical_module_path(receiver_name, receiver_fallback_type) : @container

        internal_add_method(
          method_name,
          receiver,
          comment: comment,
          directives: directives,
          modifier_comment_lines: [start_line, args_end_line, end_line].uniq,
          line_no: start_line,
          visibility: visibility,
          singleton: singleton,
          params: params,
          calls_super: calls_super,
          block_params: block_params,
          node_id: node_id,
          type_signature_lines: type_signature_lines
        )
      end

    private def internal_add_method(method_name, container, comment:, directives:, modifier_comment_lines: nil, line_no:, visibility:, singleton:, params:, calls_super:, block_params:, node_id:, type_signature_lines: nil) # :nodoc:
      module_function = @module_function && !singleton && container.equal?(@container)
      meth = AnyMethod.new(method_name, singleton: singleton)
      meth.comment = comment
      handle_code_object_directives(meth, directives) if directives
      modifier_comment_lines&.each do |line|
        handle_modifier_directive(meth, line)
      end
      return if document_suppressed?
      return unless should_document?(meth)

      mark_container_documentable(container)

      if directives && (call_seq, = directives['call-seq'])
        meth.call_seq = call_seq.lines.map(&:chomp).reject(&:empty?).join("\n") if call_seq
      end
      meth.name ||= meth.call_seq[/\A[^()\s]+/] if meth.call_seq
      meth.name ||= 'unknown'
      meth.store = @store
      meth.line = line_no
      meth.visibility = visibility
      meth.params ||= params || '()'
      meth.calls_super = calls_super
      meth.block_params ||= block_params if block_params
      meth.type_signature_lines = type_signature_lines
      # An instance method `initialize` is documented as `::new` unless the
      # :notnew: directive is given
      if method_name == 'initialize' && !singleton && !module_function
        if meth.dont_rename_initialize
          meth.visibility = :protected
        else
          meth.name = 'new'
          meth.singleton = true
          meth.visibility = :public
        end
      end

      record_location(meth)
      container.add_method(meth)
      token_stream_loader = @colorizer_context.token_stream_loader(node_id) if node_id
      meth.start_collecting_tokens(:ruby, loader: token_stream_loader)

      add_module_function_copy(meth) if module_function
    end

      # Find or create module or class from a given module name using Ruby lexical
      # nesting. If module or class does not exist, creates a module or a class
      # according to `create_mode` argument.

      def find_or_create_lexical_module_path(module_name, create_mode)
        root_name, *path, name = module_name.split('::')
        add_module = ->(mod, name, mode) {
          created =
            case mode
            when :class
              mod.add_class(NormalClass, name, 'Object').tap { |m| m.store = @store }
            when :module
              mod.add_module(NormalModule, name).tap { |m| m.store = @store }
            end
          # add_class/add_module may return an existing object created by another
          # file (in_files is not empty then), which must not be ignored here.
          # Documentable again when reopened or receiving contents outside the region.
          created.ignore if document_suppressed? && created.in_files.empty?
          created
        }
        if root_name.empty?
          mod = @top_level
        else
          @module_nesting.reverse_each do |nesting, singleton|
            next if singleton
            mod = nesting.get_module_named(root_name)
            break if mod
            # If a constant is found and it is not a module or class, RDoc can't document about it.
            # Return an anonymous module to avoid wrong document creation.
            return NormalModule.new(nil) if nesting.find_constant_named(root_name)
          end
          last_nesting, = @module_nesting.reverse_each.find { |_, singleton| !singleton }
          return mod || add_module.call(last_nesting, root_name, create_mode) unless name
          mod ||= add_module.call(last_nesting, root_name, :module)
        end
        path.each do |name|
          mod = mod.get_module_named(name) || add_module.call(mod, name, :module)
        end
        mod.get_module_named(name) || add_module.call(mod, name, create_mode)
      end

      # Resolves constant path to a full path by searching module nesting

      def resolve_constant_path(constant_path)
        owner_name, path = constant_path.split('::', 2)
        return constant_path if owner_name.empty? # ::Foo, ::Foo::Bar
        mod = nil
        @module_nesting.reverse_each do |nesting, singleton|
          next if singleton
          mod = nesting.get_module_named(owner_name)
          break if mod
        end
        mod ||= @top_level.get_module_named(owner_name)
        [mod.full_name, path].compact.join('::') if mod
      end

      # Returns a pair of owner module and constant name from a given constant path
      # using Ruby lexical nesting. Creates owner module if it does not exist.

      def find_or_create_lexical_constant_owner_name(constant_path)
        const_path, colon, name = constant_path.rpartition('::')
        if colon.empty? # class Foo
          # Within `class C` or `module C`, owner is C(== current container)
          # Within `class <<C`, owner is C.singleton_class
          # but RDoc don't track constants of a singleton class of module
          [(@singleton ? nil : @container), name]
        elsif const_path.empty? # class ::Foo
          [@top_level, name]
        else # `class Foo::Bar` or `class ::Foo::Bar`
          [find_or_create_lexical_module_path(const_path, :module), name]
        end
      end

      # Adds a constant

      def add_constant(constant_name, rhs_name, start_line, end_line, alias_path: nil)
        comment, directives = consecutive_comment(start_line)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        return if document_suppressed?

        owner, name = find_or_create_lexical_constant_owner_name(constant_name)
        return unless owner

        constant = Constant.new(name, rhs_name, comment)
        constant.store = @store
        constant.line = start_line
        constant.is_alias_for_path = alias_path
        handle_modifier_directive(constant, start_line)
        handle_modifier_directive(constant, end_line)
        # A constant marked :nodoc: must not make an ignored owner documentable
        mark_container_documentable(owner) if constant.document_self && owner.is_a?(ClassModule)
        record_location(constant)
        owner.add_constant(constant)
        return unless alias_path
        mod =
          if alias_path.start_with?('::')
            @store.find_class_or_module(alias_path)
          else
            full_name = resolve_constant_path(alias_path)
            @store.find_class_or_module(full_name)
          end
        if mod && constant.document_self
          a = owner.add_module_alias(mod, constant, @top_level)
          a.store = @store
          a.line = start_line
          record_location(a)
        end
      end

      # Adds module or class

      def add_module_or_class(module_name, start_line, end_line, is_class: false, superclass_name: nil, superclass_expr: nil)
        comment, directives = consecutive_comment(start_line)
        apply_document_control_directive(directives) if directives
        handle_code_object_directives(@container, directives) if directives
        return unless @container.document_children

        owner, name = find_or_create_lexical_constant_owner_name(module_name)
        return unless owner

        if is_class
          # RDoc::NormalClass resolves superclass name despite of the lack of module nesting information.
          # We need to fix it when RDoc::NormalClass resolved to a wrong constant name
          if superclass_name
            superclass_full_path = resolve_constant_path(superclass_name)
            superclass = @store.find_class_or_module(superclass_full_path) if superclass_full_path
            superclass_full_path ||= superclass_name
            superclass_full_path = superclass_full_path.sub(/^::/, '')
          end
          # add_class should be done after resolving superclass
          mod = owner.classes_hash[name]
          unless mod
            # add_class may return an existing class created by another file
            # (in_files is not empty then), which must not be ignored here
            mod = owner.add_class(NormalClass, name, superclass_name || superclass_expr || '::Object')
            mod.ignore if document_suppressed? && mod.in_files.empty?
          end

          # Superclass with the same full path and superclass for BasicObject are not allowed
          if superclass_name && mod.full_name != superclass_full_path && mod.full_name != 'BasicObject'
            if superclass
              mod.superclass = superclass
            elsif mod.superclass.nil? || (mod.superclass.is_a?(String) || mod.superclass.name == 'Object') && mod.superclass != superclass_full_path
              mod.superclass = superclass_full_path
            end
          end
        else
          mod = owner.modules_hash[name]
          unless mod
            mod = owner.add_module(NormalModule, name)
            mod.ignore if document_suppressed? && mod.in_files.empty?
          end
        end

        mod.store = @store
        mod.line = start_line
        handle_modifier_directive(mod, start_line)
        handle_modifier_directive(mod, end_line)
        unless document_suppressed?
          # In a :stopdoc:/:enddoc: region, the container is still created as a
          # namespace but is not recorded to this file nor documented.
          # The body is also visited: an inner :startdoc: re-enables documentation
          # in a :stopdoc: region (not in an :enddoc: region), and nested
          # namespaces need to be created for later promotion from other files
          if mod.ignored?
            # Promotes the owner chain too, unless mod received :nodoc:
            mark_container_documentable(mod)
          else
            # A class/module marked :nodoc: must not make an ignored owner documentable
            mark_container_documentable(owner) if mod.document_self && owner.is_a?(ClassModule)
            record_location(mod)
          end
          mod.add_comment(comment, @top_level) if comment
        end
        mod
      end

    private

      # Extracts RBS type signature lines (#: ...) from raw comment text.
      # Mutates the input text to remove the extracted lines.
      # Returns an array of extracted type signature lines, or nil if none are
      # found. The array may contain multiple lines for overloaded signatures.

      def extract_type_signature!(text, start_line)
        return nil unless text.include?('#:')

        lines = text.lines
        sig_lines, doc_lines = lines.partition { |l| l.match?(RBS_SIG_LINE) }
        return nil if sig_lines.empty?

        first_sig_line = start_line + lines.index(sig_lines.first)
        text.replace(doc_lines.join)
        type_signatures_from(sig_lines, first_sig_line)
      end

      def modifier_type_signatures(line_no)
        return nil unless (comment = @modifier_comments[line_no])
        return nil unless comment.match?(RBS_SIG_LINE)

        type_signatures_from([comment], line_no)
      end

      def type_signatures_from(sig_lines, first_sig_line)
        sig_lines = sig_lines.map { |line| line.sub(RBS_SIG_LINE, '').strip }.reject(&:empty?)
        return nil if sig_lines.empty?

        warn_invalid_type_signature(sig_lines, first_sig_line)
        sig_lines
      end

      def warn_invalid_type_signature(type_signature_lines, line_no)
        type_signature_lines.each_with_index do |line, i|
          next if RbsHelper.valid_method_type?(line)
          next if RbsHelper.valid_type?(line)
          @options.warn "#{@top_level.relative_name}:#{line_no + i}: invalid RBS type signature: #{line.inspect}"
        end
      end

      class RDocVisitor < Prism::Visitor # :nodoc:
        def initialize(scanner, top_level, store)
          @scanner = scanner
          @top_level = top_level
          @store = store
        end

        def visit_if_node(node)
          if node.end_keyword
            super
          else
            # Visit with the order in text representation to handle this method comment
            # # comment
            # def f
            # end if call_node
            node.statements.accept(self)
            node.predicate.accept(self)
          end
        end
        alias visit_unless_node visit_if_node

        def visit_call_node(node)
          @scanner.process_comments_until(node.location.start_line - 1)
          if node.receiver.nil?
            case node.name
            when :attr
              _visit_call_attr_reader_writer_accessor(node, 'R')
            when :attr_reader
              _visit_call_attr_reader_writer_accessor(node, 'R')
            when :attr_writer
              _visit_call_attr_reader_writer_accessor(node, 'W')
            when :attr_accessor
              _visit_call_attr_reader_writer_accessor(node, 'RW')
            when :include
              _visit_call_include(node)
            when :extend
              _visit_call_extend(node)
            when :public
              super
              _visit_call_public_private_protected(node, :public)
            when :private
              super
              _visit_call_public_private_protected(node, :private)
            when :protected
              super
              _visit_call_public_private_protected(node, :protected)
            when :private_constant
              _visit_call_private_constant(node)
            when :public_constant
              _visit_call_public_constant(node)
            when :require
              _visit_call_require(node)
            when :alias_method
              _visit_call_alias_method(node)
            when :module_function
              super
              _visit_call_module_function(node)
            when :public_class_method
              super
              _visit_call_public_private_class_method(node, :public)
            when :private_class_method
              super
              _visit_call_public_private_class_method(node, :private)
            else
              super
            end
          else
            super
          end
        end

        def visit_block_node(node)
          @scanner.with_in_proc_block do
            # include, extend and method definition inside block are not documentable.
            # visibility methods and attribute definition methods should be ignored inside block.
            super
          end
        end

        def visit_alias_method_node(node)
          return if @scanner.in_proc_block
          @scanner.process_comments_until(node.location.start_line - 1)
          return unless node.old_name.is_a?(Prism::SymbolNode) && node.new_name.is_a?(Prism::SymbolNode)
          @scanner.add_alias_method(node.old_name.value.to_s, node.new_name.value.to_s, node.location.start_line)
        end

        def visit_module_node(node)
          node.constant_path.accept(self)
          @scanner.process_comments_until(node.location.start_line - 1)
          module_name = constant_path_string(node.constant_path)
          mod = @scanner.add_module_or_class(module_name, node.location.start_line, node.location.end_line) if module_name
          if mod
            @scanner.with_container(mod) do
              node.body&.accept(self)
              @scanner.process_comments_until(node.location.end_line)
            end
          else
            @scanner.skip_comments_until(node.location.end_line)
          end
        end

        def visit_class_node(node)
          node.constant_path.accept(self)
          node.superclass&.accept(self)
          @scanner.process_comments_until(node.location.start_line - 1)
          superclass_name = constant_path_string(node.superclass) if node.superclass
          superclass_expr = node.superclass.slice if node.superclass && !superclass_name
          class_name = constant_path_string(node.constant_path)
          klass = @scanner.add_module_or_class(class_name, node.location.start_line, node.location.end_line, is_class: true, superclass_name: superclass_name, superclass_expr: superclass_expr) if class_name
          if klass
            @scanner.with_container(klass) do
              node.body&.accept(self)
              @scanner.process_comments_until(node.location.end_line)
            end
          else
            @scanner.skip_comments_until(node.location.end_line)
          end
        end

        def visit_singleton_class_node(node)
          # A comment linked to the `class << ...` line (e.g. a document control
          # directive) belongs to the enclosing scope, not to the singleton scope
          @scanner.process_comments_until(node.location.start_line)

          if @scanner.has_modifier_nodoc?(node.location.start_line)
            # Skip visiting inside the singleton class. Also skips creation of node.expression as a module
            @scanner.skip_comments_until(node.location.end_line)
            return
          end

          expression = node.expression
          expression = expression.body.body.first if expression.is_a?(Prism::ParenthesesNode) && expression.body&.body&.size == 1

          case expression
          when Prism::ConstantWriteNode
            # Accept `class << (NameErrorCheckers = Object.new)` as a module which is not actually a module
            mod = @scanner.container.add_module(NormalModule, expression.name.to_s)
            mod.ignore if @scanner.document_suppressed? && mod.in_files.empty?
          when Prism::ConstantPathNode, Prism::ConstantReadNode
            expression_name = constant_path_string(expression)
            # If a constant_path does not exist, RDoc creates a module
            mod = @scanner.find_or_create_lexical_module_path(expression_name, :module) if expression_name
          when Prism::SelfNode
            mod = @scanner.container if @scanner.container != @top_level
          end
          expression.accept(self)
          if mod
            @scanner.with_container(mod, singleton: true) do
              node.body&.accept(self)
              @scanner.process_comments_until(node.location.end_line)
            end
          else
            @scanner.skip_comments_until(node.location.end_line)
          end
        end

        def visit_def_node(node)
          start_line = node.location.start_line
          args_end_line = node.parameters&.location&.end_line || start_line
          end_line = node.location.end_line
          @scanner.process_comments_until(start_line - 1)

          return if @scanner.in_proc_block

          case node.receiver
          when Prism::NilNode, Prism::TrueNode, Prism::FalseNode
            visibility = :public
            singleton = false
            receiver_name =
              case node.receiver
              when Prism::NilNode
                'NilClass'
              when Prism::TrueNode
                'TrueClass'
              when Prism::FalseNode
                'FalseClass'
              end
            receiver_fallback_type = :class
          when Prism::SelfNode
            # singleton method of a singleton class is not documentable
            return if @scanner.singleton
            visibility = :public
            singleton = true
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            visibility = :public
            singleton = true
            receiver_name = constant_path_string(node.receiver)
            receiver_fallback_type = :module
            return unless receiver_name
          when nil
            visibility = @scanner.visibility
            singleton = @scanner.singleton
          else
            # `def (unknown expression).method_name` is not documentable
            return
          end
          name = node.name.to_s
          params, block_params, calls_super = MethodSignatureVisitor.scan_signature(node)
          @scanner.add_method(
            name,
            receiver_name: receiver_name,
            receiver_fallback_type: receiver_fallback_type,
            visibility: visibility,
            singleton: singleton,
            params: params,
            block_params: block_params,
            calls_super: calls_super,
            node_id: node.node_id,
            start_line: start_line,
            args_end_line: args_end_line,
            end_line: end_line
          )
        ensure
          @scanner.skip_comments_until(end_line)
        end

        def visit_constant_path_write_node(node)
          @scanner.process_comments_until(node.location.start_line - 1)
          path = constant_path_string(node.target)
          return unless path

          alias_path = constant_path_string(node.value)
          @scanner.add_constant(
            path,
            alias_path || node.value.slice,
            node.location.start_line,
            node.location.end_line,
            alias_path: alias_path
          )
          @scanner.skip_comments_until(node.location.end_line)
          # Do not traverse rhs not to document `A::B = Struct.new{def undocumentable_method; end}`
        end

        def visit_constant_write_node(node)
          @scanner.process_comments_until(node.location.start_line - 1)
          alias_path = constant_path_string(node.value)
          @scanner.add_constant(
            node.name.to_s,
            alias_path || node.value.slice,
            node.location.start_line,
            node.location.end_line,
            alias_path: alias_path
          )
          @scanner.skip_comments_until(node.location.end_line)
          # Do not traverse rhs not to document `A = Struct.new{def undocumentable_method; end}`
        end

        private

        def constant_arguments_names(call_node)
          return unless call_node.arguments
          names = call_node.arguments.arguments.map { |arg| constant_path_string(arg) }
          names.all? ? names : nil
        end

        def call_node_name_arguments(call_node)
          @scanner.call_node_name_arguments(call_node)
        end

        def symbol_arguments(call_node)
          arguments_node = call_node.arguments
          return unless arguments_node && arguments_node.arguments.all? { |arg| arg.is_a?(Prism::SymbolNode)}
          arguments_node.arguments.map { |arg| arg.value.to_sym }
        end

        def visibility_method_arguments(call_node, singleton:)
          arguments_node = call_node.arguments
          return unless arguments_node
          names = call_node_name_arguments(call_node)
          if names
            # module_function :foo, "bar"
            return names
          else
            return unless arguments_node.arguments.size == 1
            arg = arguments_node.arguments.first
            return unless arg.is_a?(Prism::DefNode)

            if singleton
              # `private_class_method def foo; end` `private_class_method def not_self.foo; end` should be ignored
              return unless arg.receiver.is_a?(Prism::SelfNode)
            else
              # `module_function def something.foo` should be ignored
              return if arg.receiver
            end
            # `module_function def foo; end` or `private_class_method def self.foo; end`
            [arg.name.to_s]
          end
        end

        def constant_path_string(node)
          case node
          when Prism::ConstantReadNode
            node.name.to_s
          when Prism::ConstantPathNode
            parent_name = node.parent ? constant_path_string(node.parent) : ''
            "#{parent_name}::#{node.name}" if parent_name
          end
        end

        def _visit_call_require(call_node)
          return if @scanner.document_suppressed?
          return unless call_node.arguments&.arguments&.size == 1
          arg = call_node.arguments.arguments.first
          return unless arg.is_a?(Prism::StringNode)
          @scanner.container.add_require(Require.new(arg.unescaped, nil))
        end

        def _visit_call_module_function(call_node)
          return if @scanner.in_proc_block || @scanner.singleton
          if call_node.arguments.nil?
            @scanner.start_module_function
          else
            names = visibility_method_arguments(call_node, singleton: false)&.map(&:to_s)
            @scanner.change_method_to_module_function(names) if names
          end
        end

        def _visit_call_public_private_class_method(call_node, visibility)
          return if @scanner.in_proc_block || @scanner.singleton
          names = visibility_method_arguments(call_node, singleton: true)
          @scanner.change_method_visibility(names, visibility, singleton: true) if names
        end

        def _visit_call_public_private_protected(call_node, visibility)
          return if @scanner.in_proc_block
          arguments_node = call_node.arguments
          if arguments_node.nil? # `public` `private`
            @scanner.visibility = visibility
          else # `public :foo, :bar`, `private def foo; end`
            names = visibility_method_arguments(call_node, singleton: false)
            @scanner.change_method_visibility(names, visibility) if names
          end
        end

        def _visit_call_alias_method(call_node)
          return if @scanner.in_proc_block

          new_name, old_name, *rest = symbol_arguments(call_node)
          return unless old_name && new_name && rest.empty?
          @scanner.add_alias_method(old_name.to_s, new_name.to_s, call_node.location.start_line)
        end

        def _visit_call_include(call_node)
          return if @scanner.in_proc_block

          names = constant_arguments_names(call_node)
          line_no = call_node.location.start_line
          return unless names

          if @scanner.singleton
            @scanner.add_extends(names, line_no)
          else
            @scanner.add_includes(names, line_no)
          end
        end

        def _visit_call_extend(call_node)
          return if @scanner.in_proc_block

          names = constant_arguments_names(call_node)
          @scanner.add_extends(names, call_node.location.start_line) if names && !@scanner.singleton
        end

        def _visit_call_public_constant(call_node)
          return if @scanner.in_proc_block || @scanner.singleton
          names = call_node_name_arguments(call_node)
          @scanner.container.set_constant_visibility_for(names, :public) if names
        end

        def _visit_call_private_constant(call_node)
          return if @scanner.in_proc_block || @scanner.singleton
          names = call_node_name_arguments(call_node)
          @scanner.container.set_constant_visibility_for(names, :private) if names
        end

        def _visit_call_attr_reader_writer_accessor(call_node, rw)
          return if @scanner.in_proc_block
          names = call_node_name_arguments(call_node)
          @scanner.add_attributes(names, rw, call_node.location.start_line, call_node.location.end_line) if names
        end

        class MethodSignatureVisitor < Prism::Visitor # :nodoc:
          class << self
            def scan_signature(def_node)
              visitor = new
              def_node.body&.accept(visitor)
              params = "(#{def_node.parameters&.slice})"
              block_params = visitor.yields.first
              [params, block_params, visitor.calls_super]
            end
          end

          attr_reader :params, :yields, :calls_super

          def initialize
            @params = nil
            @calls_super = false
            @yields = []
          end

          def visit_def_node(node)
            # stop traverse inside nested def
          end

          def visit_yield_node(node)
            @yields << (node.arguments&.slice || '')
          end

          def visit_super_node(node)
            @calls_super = true
            super
          end

          def visit_forwarding_super_node(node)
            @calls_super = true
          end
        end
      end
    end
  end
end
