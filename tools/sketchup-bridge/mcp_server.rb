# MCP server giving an AI agent tools that work in SketchUp through the bridge
# (server.rb): `evaluate_ruby` runs code, `run_tests` runs TestUp tests, and
# `find_profile_tests`, `run_profile` and `run_benchmark` work with SpeedUp's
# profile tests. Claude Code starts it from .mcp.json and talks to it over stdio. Other agents
# that support MCP servers over stdio can start it the same way.
#
# Implements just the part of MCP this needs, so that it runs with any Ruby 2.7
# or newer on PATH and needs no gems.

require 'json'
require_relative 'benchmark_chart'
require_relative 'client'
require_relative 'profile_chart'

module SketchUpBridge
  module MCPServer

    # Used when the client doesn't ask for a particular version.
    PROTOCOL_VERSION = '2025-06-18'

    # The part of `run_tests` that runs inside SketchUp.
    RUN_TESTS_IN_SKETCHUP = File.expand_path('run_tests.rb', __dir__)

    # The part of the SpeedUp tools that runs inside SketchUp.
    SPEEDUP_IN_SKETCHUP = File.expand_path('speedup_runner.rb', __dir__)

    EVALUATE_RUBY = {
      name: 'evaluate_ruby',
      description: <<~TEXT,
        Evaluate Ruby code in the running SketchUp instance. Returns the value of
        the last expression, as `inspect` shows it, preceded by anything the code
        printed.

        The code runs at top level on SketchUp's main thread, with the full
        SketchUp Ruby API available, like the Ruby Console. Local variables
        persist between calls. SketchUp is frozen until the code finishes, so
        avoid anything long-running or interactive, such as UI.messagebox.

        Wrap changes to the model in model.start_operation(name, true) and
        model.commit_operation, so that they are a single step the user can undo.

        Every result ends with which model is active. The user can work in this
        instance too. When they have created, opened or switched to another
        model since the previous call, the code is not run, and the result says
        so. Ask the user before sending it again, unless they have already said
        to work in that model.

        Say in `description` what the call is for. The user sees it in
        SketchUp's viewport while the code runs, and after that with the time
        it finished, so they can tell what you are doing in their SketchUp.
      TEXT
      inputSchema: {
        type: 'object',
        properties: {
          code: { type: 'string', description: 'The Ruby code to evaluate.' },
          description: {
            type: 'string',
            description: 'A few words for the user on what this call is for, such as "Checking the ' \
                         'face normals of the cube". One line. It is cut off after 80 characters.'
          }
        },
        required: %w[code description]
      }
    }.freeze

    RUN_TESTS = {
      name: 'run_tests',
      description: <<~TEXT,
        Run TestUp tests in the running SketchUp instance, and report which
        failed, with their messages and locations.

        Tests run in the active model, and many clear it first. So this refuses
        to run while the model has unsaved changes, unless the only changes
        since the previous run came from tests, profile tests or benchmarks.
        It also refuses when the active model was created, opened or switched
        to outside the bridge, which is what it looks like when the user opens
        a model of their own.
        If it refuses, ask the user before passing discard_model_changes or
        accept_switched_model.

        Test files are loaded again on every run, but the extension code they
        test is not. After changing the extension, pass its folder in `reload`.

        While the tests run, SketchUp's viewport tells the user which suite is
        running, and afterwards how it went.

        TestUp and the extension under test have to be loaded in SketchUp
        already. When one of them isn't, the result says how to set it up. Guide
        the user through that setup, and ask before cloning or installing
        anything.
      TEXT
      inputSchema: {
        type: 'object',
        properties: {
          suite: {
            type: 'string',
            description: 'The test suite: the folder holding the TC_*.rb files. Relative paths are relative to the project.'
          },
          tests: {
            type: 'array', items: { type: 'string' },
            description: 'Test cases or single tests to run, such as "TC_Main" or "TC_Main#test_create_cube". ' \
                         'The namespace can be left out. Runs the whole suite when omitted.'
          },
          reload: {
            type: 'array', items: { type: 'string' },
            description: 'Files or folders of extension code to load again before running, such as ' \
                         '"src/ex_hello_cube". Folders are searched for .rb files recursively.'
          },
          seed: {
            type: 'integer',
            description: 'Minitest seed, to repeat the test order of an earlier run. Random when omitted.'
          },
          discard_model_changes: {
            type: 'boolean',
            description: 'Run even though the model has unsaved changes, which the tests may throw away.'
          },
          accept_switched_model: {
            type: 'boolean',
            description: 'Run even though the active model was created, opened or switched to outside the ' \
                         'bridge, most likely by the user. Only once the user has agreed to tests running in it.'
          }
        },
        required: ['suite']
      }
    }.freeze

    # The SpeedUp version that the SpeedUp tools need. Keep it in sync with
    # speedup_runner.rb, which checks it inside SketchUp.
    SPEEDUP_VERSION = '0.4.0'

    # What the SpeedUp tools say about SpeedUp and ruby-prof not being loaded.
    SPEEDUP_SETUP = <<~TEXT.strip.freeze
      SpeedUp #{SPEEDUP_VERSION} or newer has to be loaded in SketchUp, and
      profiling also needs the ruby-prof that SpeedUp installs. When something
      is missing, the result says how to set it up. Guide the user through that
      setup, and ask before cloning or installing anything.
    TEXT

    # What the SpeedUp tools say about the model, like run_tests.
    SPEEDUP_GUARD = <<~TEXT.strip.freeze
      Profile tests and benchmarks run in the active model, and may clear it.
      So they are refused while the model has unsaved changes, unless the only
      changes since the previous run came from tests, profile tests or
      benchmarks. They are also refused when the active model was created,
      opened or switched to outside the bridge, which is what it looks like when
      the user opens a model of their own. If they are refused, ask the user
      before passing discard_model_changes or accept_switched_model.
    TEXT

    FOLDER = {
      type: 'string',
      description: 'The folder holding the PR_*.rb profile test files. Its subfolders are searched too. ' \
                   'Relative paths are relative to the project.'
    }.freeze

    RELOAD = {
      type: 'array', items: { type: 'string' },
      description: 'Files or folders of extension code to load again before running, such as ' \
                   '"src/ex_hello_cube". Folders are searched for .rb files recursively.'
    }.freeze

    DISCARD_MODEL_CHANGES = {
      type: 'boolean',
      description: 'Run even though the model has unsaved changes, which the run may throw away.'
    }.freeze

    ACCEPT_SWITCHED_MODEL = {
      type: 'boolean',
      description: 'Run even though the active model was created, opened or switched to outside the ' \
                   'bridge, most likely by the user. Only once the user has agreed to running in it.'
    }.freeze

    FIND_PROFILE_TESTS = {
      name: 'find_profile_tests',
      description: <<~TEXT,
        List the SpeedUp profile tests of an extension: the profile test classes
        in a folder, and the tests of each. Profile tests are classes derived
        from SpeedUp::ProfileTest, in PR_*.rb files, with a method for each test
        whose name starts with profile_.

        The files are loaded in SketchUp to find the classes, which doesn't
        change the model. Loading a file again doesn't remove what it no longer
        defines, so a class or test that was renamed or deleted is still listed,
        and still runs, until SketchUp is restarted.

        #{SPEEDUP_SETUP}
      TEXT
      inputSchema: {
        type: 'object',
        properties: { folder: FOLDER },
        required: ['folder']
      }
    }.freeze

    RUN_PROFILE = {
      name: 'run_profile',
      description: <<~TEXT,
        Profile code in the running SketchUp instance with SpeedUp and
        ruby-prof, and report where the time went: the time per extension, the
        hot path down to the method that takes the most time itself, and the
        slowest calls to SketchUp's API. Profiles SpeedUp profile tests, or Ruby
        code given in `code`.

        A single run reports all of its figures. Several runs report one line
        each, so profile a single test for the details.

        The result is text. When the user asks for a chart of a single run,
        pass `chart`: the result then also holds the chart, as HTML, in a part
        of its own. Show that HTML in the conversation as it is, with a tool
        that draws HTML, such as show_widget. Change it only when the user asks
        for changes. Don't offer a chart after every run.

        `show_window` also opens SpeedUp's Profiling Results window in
        SketchUp, with its reports, such as a flame graph, for the user to
        explore there. Only pass it when the user asks for it.

        #{SPEEDUP_GUARD}
        Code given in `code` is not refused for unsaved changes. It runs the way
        evaluate_ruby runs code, so wrap changes to the model in an operation.
        Like evaluate_ruby, it is refused once after the model was switched
        outside the bridge.

        Test files are loaded again on every run, but the extension code they
        profile is not. After changing the extension, pass its folder in
        `reload`.

        While it runs, SketchUp's viewport tells the user what is being
        profiled, and afterwards how it went.

        #{SPEEDUP_SETUP}
      TEXT
      inputSchema: {
        type: 'object',
        properties: {
          folder: FOLDER,
          tests: {
            type: 'array', items: { type: 'string' },
            description: 'Profile test classes or single tests to run, such as "PR_Mesh" or ' \
                         '"PR_Mesh#profile_subdivide". The namespace and the profile_ prefix can be left ' \
                         'out. Runs every test in the folder when omitted.'
          },
          code: {
            type: 'string',
            description: 'Ruby code to profile, in place of profile tests. It runs at top level, like the ' \
                         'code of evaluate_ruby, and can use the local variables that evaluate_ruby calls ' \
                         'left. Local variables it creates are gone afterwards.'
          },
          description: {
            type: 'string',
            description: 'With `code`: a few words for the user on what is being profiled, such as ' \
                         '"Adding 1000 faces". One line.'
          },
          reload: RELOAD,
          chart: {
            type: 'boolean',
            description: 'Also return a chart of the hot path, as HTML. Only for a single test or code, and ' \
                         'only when the user asks for a chart.'
          },
          show_window: {
            type: 'boolean',
            description: "Also open SpeedUp's Profiling Results window in SketchUp. Only for a single " \
                         'test or code, and only when the user asks for it.'
          },
          discard_model_changes: DISCARD_MODEL_CHANGES,
          accept_switched_model: ACCEPT_SWITCHED_MODEL
        }
      }
    }.freeze

    RUN_BENCHMARK = {
      name: 'run_benchmark',
      description: <<~TEXT,
        Benchmark SpeedUp profile tests in the running SketchUp instance: run
        every test of a profile test class without profiling it, and report
        how long each took. With `repeat`, each test runs that many times, and
        the result gives the median, the shortest and the longest time.

        Benchmarks time a whole class, so name classes, not single tests. To
        see where the time goes in a test, use run_profile.

        The result is text. When the user asks for a chart, pass `chart`: the
        result then also holds the chart, as HTML, in a part of its own. Show
        that HTML in the conversation as it is, with a tool that draws HTML,
        such as show_widget. Change it only when the user asks for changes.
        Don't offer a chart after every run.

        #{SPEEDUP_GUARD}

        Test files are loaded again on every run, but the extension code they
        time is not. After changing the extension, pass its folder in `reload`.

        While it runs, SketchUp's viewport tells the user what is being
        benchmarked, and afterwards how it went.

        #{SPEEDUP_SETUP}
      TEXT
      inputSchema: {
        type: 'object',
        properties: {
          folder: FOLDER,
          tests: {
            type: 'array', items: { type: 'string' },
            description: 'Profile test classes to benchmark, such as "PR_Mesh". The namespace can be left ' \
                         'out. Benchmarks every class in the folder when omitted.'
          },
          repeat: {
            type: 'integer', minimum: 1,
            description: 'How many times to run each test. 1 when omitted.'
          },
          chart: {
            type: 'boolean',
            description: 'Also return a chart of the times, as HTML. Only when the user asks for a chart.'
          },
          reload: RELOAD,
          discard_model_changes: DISCARD_MODEL_CHANGES,
          accept_switched_model: ACCEPT_SWITCHED_MODEL
        },
        required: ['folder']
      }
    }.freeze

    TOOLS = [EVALUATE_RUBY, RUN_TESTS, FIND_PROFILE_TESTS, RUN_PROFILE, RUN_BENCHMARK].freeze

    # In place of the bridge's own refusal, which says to send the request
    # again. That isn't enough for code that may clear the model.
    MODEL_SWITCHED = 'Not run: the active model in SketchUp is not the one the previous call left. It was ' \
                     'created, opened or switched to outside the bridge, most likely by the user, so it may ' \
                     'hold their work.'

    CODE_NOT_RUN = "#{MODEL_SWITCHED} Ask the user, then pass accept_switched_model if the code may be " \
                   'profiled in this model.'.freeze

    # Finding tests doesn't change the model, but the refusal is what tells
    # the agent that the model was switched, so it is passed on all the same.
    FIND_NOT_RUN = "#{MODEL_SWITCHED} Finding profile tests doesn't change the model, so the call can be " \
                   'sent again. Ask the user before running anything else in this model.'.freeze

    NO_FOLDER = 'Give `folder`, the folder with the profile tests.'.freeze

    # @param [String] what what would have run, such as "Tests"
    def self.not_run(what)
      "#{MODEL_SWITCHED} #{what} can clear the model. Ask the user, then pass accept_switched_model if the " \
        "#{what.downcase} may run in this model."
    end

    def self.run
      $stdin.binmode
      $stdout.binmode
      $stdout.sync = true

      $stdin.each_line do |line|
        next if line.strip.empty?

        reply = begin
          handle(JSON.parse(line.force_encoding(Encoding::UTF_8)))
        rescue JSON::ParserError => error
          { jsonrpc: '2.0', id: nil, error: { code: -32_700, message: error.message } }
        end
        $stdout.write("#{JSON.generate(reply)}\n") if reply
      end
    end

    # Returns the reply to send, or nil for notifications, which get none.
    def self.handle(message)
      return nil unless message.key?('id')

      params = message['params'] || {}
      result = case message['method']
               when 'initialize'
                 {
                   protocolVersion: params['protocolVersion'] || PROTOCOL_VERSION,
                   capabilities: { tools: {} },
                   serverInfo: { name: 'sketchup-bridge', version: '1.0.0' }
                 }
               when 'ping'
                 {}
               when 'tools/list'
                 { tools: TOOLS }
               when 'tools/call'
                 arguments = params['arguments'] || {}
                 case params['name']
                 when EVALUATE_RUBY[:name] then call_tool { evaluate_ruby(arguments) }
                 when RUN_TESTS[:name] then call_tool { run_tests(arguments) }
                 when FIND_PROFILE_TESTS[:name] then call_tool { find_profile_tests(arguments) }
                 when RUN_PROFILE[:name] then call_tool { run_profile(arguments) }
                 when RUN_BENCHMARK[:name] then call_tool { run_benchmark(arguments) }
                 else return error_reply(message, -32_602, "Unknown tool: #{params['name']}")
                 end
               else
                 return error_reply(message, -32_601, "Method not found: #{message['method']}")
               end
      { jsonrpc: '2.0', id: message['id'], result: result }
    end

    def self.error_reply(message, code, text)
      { jsonrpc: '2.0', id: message['id'], error: { code: code, message: text } }
    end

    # The block returns the text for the tool result, or an array of texts for
    # a result in several parts, and whether it's an error.
    def self.call_tool
      text, error = yield
      tool_result(text, error: error)
    rescue NotRunning, InvalidPort => error
      tool_result(error.message, error: true)
    rescue StandardError => error
      tool_result("Could not talk to the SketchUp bridge: #{error.class}: #{error.message}", error: true)
    end

    def self.tool_result(text, error:)
      { content: Array(text).map { |part| { type: 'text', text: part } }, isError: error }
    end

    def self.evaluate_ruby(arguments)
      response = SketchUpBridge.evaluate(arguments['code'].to_s, arguments['description'])
      text = response['output'].to_s
      if response['success']
        text += "=> #{response['result']}"
      else
        text += error_text(response)
      end
      [with_model(text, response), !response['success']]
    end

    # Adds which model is active.
    def self.with_model(text, response)
      [text, SketchUpBridge.model_status(response)].compact.join("\n\n")
    end

    def self.run_tests(arguments)
      options = {
        'suite' => expand_path(arguments['suite'].to_s),
        # Array(), as a single name or path may come as a string.
        'tests' => Array(arguments['tests']),
        'reload' => Array(arguments['reload']).map { |path| expand_path(path) },
        'seed' => arguments['seed'],
        'discard_model_changes' => arguments['discard_model_changes'] == true,
        'accept_switched_model' => arguments['accept_switched_model'] == true
      }
      code = in_sketchup(RUN_TESTS_IN_SKETCHUP, "SketchUpBridge::RunTests.run(#{options_code(options)})")
      response = evaluate(code, running(options), options['accept_switched_model'])
      text, error = test_result(response)
      [with_model(text, response), error]
    end

    # Code that loads the part of a tool that runs inside SketchUp, and then
    # runs it.
    #
    # @param [String] file
    # @param [String] call the code that runs it
    def self.in_sketchup(file, call)
      # Warnings about constants being defined again, from loading the file a
      # second time, would otherwise end up in front of the JSON. The code
      # runs at top level, where the agent's local variables are, so the
      # setting is kept in a block parameter, which can't replace one of them.
      "lambda { |verbose|\n" \
        "  begin\n" \
        "    $VERBOSE = nil\n" \
        "    load #{file.dump}\n" \
        "  ensure\n" \
        "    $VERBOSE = verbose\n" \
        "  end\n" \
        "}.call($VERBOSE)\n" \
        "#{call}"
    end

    # @param [Hash] options
    # @return [String] code that gives the options inside SketchUp
    def self.options_code(options)
      "JSON.parse(#{JSON.generate(options).dump})"
    end

    # @param [Boolean] accept_switched_model whether the user has agreed to
    #   running in a model that was switched to outside the bridge
    def self.evaluate(code, description, accept_switched_model)
      response = SketchUpBridge.evaluate(code, description)
      # The bridge refuses the first request after the model was switched,
      # and runs it when it is sent again.
      response = SketchUpBridge.evaluate(code, description) if response['model_changed'] && accept_switched_model
      response
    end

    # What SketchUp shows the user while the tests run. run_tests.rb replaces
    # it with how they went.
    def self.running(options)
      suite = File.basename(options['suite'])
      tests = options['tests']
      return "Running the #{suite} tests" if tests.empty?
      return "Running #{tests.first} from #{suite}" if tests.size == 1

      "Running part of the #{suite} tests"
    end

    def self.test_result(response)
      return [not_run('Tests'), true] if response['model_changed']

      report, problem = parse_report(response, 'the test runner')
      return [problem, true] if problem

      [test_report(report), false]
    end

    # The JSON that the part of a tool inside SketchUp wrote, or why there is
    # none: the bridge failed, or the tool refused to run or failed.
    #
    # @param [Hash] response
    # @param [String] runner what wrote the JSON, for when it isn't JSON
    # @return [Array] the report, or nil and the text for the tool result
    def self.parse_report(response, runner)
      return [nil, error_text(response)] unless response['success']

      report = begin
        JSON.parse(response['output'])
      rescue JSON::ParserError
        return [nil, "Unexpected output from #{runner}:\n#{response['output']}"]
      end
      return [nil, report['refused']] if report['refused']
      if report['error']
        parts = [report['error'], *report['backtrace'], report['output'], report['hint']]
        return [nil, parts.compact.join("\n").strip]
      end

      [report, nil]
    end

    def self.find_profile_tests(arguments)
      return [NO_FOLDER, true] unless folder?(arguments)

      folder = expand_path(arguments['folder'].to_s)
      code = speedup_code('find', 'folder' => folder)
      response = SketchUpBridge.evaluate(code, "Finding the profile tests in #{File.basename(folder)}")
      return [with_model(FIND_NOT_RUN, response), true] if response['model_changed']

      report, problem = parse_report(response, 'the SpeedUp tools')
      text = problem || found_report(report, folder)
      [with_model(text, response), !problem.nil?]
    end

    def self.run_profile(arguments)
      code = arguments['code']
      if code.nil? && !folder?(arguments)
        return ['Give either `folder`, with the profile tests, or `code` to profile.', true]
      end

      options = speedup_options(arguments)
      options['code'] = code.to_s if code
      options['show_window'] = arguments['show_window'] == true
      response = evaluate(speedup_code('profile', options), profiling(options, arguments['description']),
                          options['accept_switched_model'])
      if response['model_changed']
        return [with_model(code ? CODE_NOT_RUN : not_run('Profile tests'), response), true]
      end

      report, problem = parse_report(response, 'the SpeedUp tools')
      return [with_model(problem, response), true] if problem

      text = profile_report(report, options['show_window'])
      return [with_model(text, response), false] unless arguments['chart'] == true

      chart, note = chart_for(report['runs'])
      text = with_model([text, note].compact.join("\n"), response)
      [chart ? [text, chart] : text, false]
    end

    # @return [Array] the chart's HTML, or nil and why there is none
    def self.chart_for(runs)
      return [nil, 'A chart is made only for a single run.'] unless runs.size == 1
      # The text already says why the run failed.
      return [nil, nil] if runs.first['error']

      html = ProfileChart.html(runs.first)
      html ? [html, nil] : [nil, 'There is no chart, as the run gave no figures.']
    end

    def self.run_benchmark(arguments)
      return [NO_FOLDER, true] unless folder?(arguments)

      options = speedup_options(arguments)
      options['repeat'] = arguments['repeat']
      response = evaluate(speedup_code('benchmark', options), benchmarking(options),
                          options['accept_switched_model'])
      return [with_model(not_run('Benchmarks'), response), true] if response['model_changed']

      report, problem = parse_report(response, 'the SpeedUp tools')
      return [with_model(problem, response), true] if problem

      text = benchmark_report(report)
      return [with_model(text, response), false] unless arguments['chart'] == true

      chart = BenchmarkChart.html(report)
      return [with_model("#{text}\nThere is no chart, as no test has a time.", response), false] unless chart

      [[with_model(text, response), chart], false]
    end

    # Without a folder, the project would be searched, and every PR_*.rb file
    # in it loaded.
    def self.folder?(arguments)
      !arguments['folder'].to_s.strip.empty?
    end

    # The options that run_profile and run_benchmark share.
    def self.speedup_options(arguments)
      {
        'folder' => arguments['folder'] && expand_path(arguments['folder'].to_s),
        # Array(), as a single name or path may come as a string.
        'tests' => Array(arguments['tests']),
        'reload' => Array(arguments['reload']).map { |path| expand_path(path) },
        'discard_model_changes' => arguments['discard_model_changes'] == true,
        'accept_switched_model' => arguments['accept_switched_model'] == true
      }
    end

    # @param [String] action "find", "profile" or "benchmark"
    def self.speedup_code(action, options)
      in_sketchup(SPEEDUP_IN_SKETCHUP, "SketchUpBridge::SpeedUpRunner.run(#{action.dump}, #{options_code(options)})")
    end

    # What SketchUp shows the user while profiling. speedup_runner.rb replaces
    # it with how it went.
    def self.profiling(options, description)
      if options['code']
        description = description.to_s.strip
        return description.empty? ? 'Profiling code' : "Profiling: #{description}"
      end

      "Profiling #{which_tests(options)}"
    end

    def self.benchmarking(options)
      "Benchmarking #{which_tests(options)}"
    end

    def self.which_tests(options)
      folder = File.basename(options['folder'])
      tests = options['tests']
      return "the #{folder} profile tests" if tests.empty?
      return "#{tests.first} from #{folder}" if tests.size == 1

      "part of the #{folder} profile tests"
    end

    def self.found_report(report, folder)
      classes = report['classes']
      lines = ["#{count(classes.size, 'profile test class', 'profile test classes')} in #{shorter(folder)}:"]
      classes.each do |klass|
        lines << ''
        lines << "#{klass['name']} (#{shorter(klass['file'])})"
        klass['tests'].each { |test| lines << "  #{test}" }
      end
      lines.concat(load_errors(report))
      lines.join("\n")
    end

    # @param [Boolean] show_window whether the window was asked for
    def self.profile_report(report, show_window)
      runs = report['runs']
      lines = if runs.size == 1
                run_details(runs.first)
              else
                ["Profiled #{count(runs.size, 'test')}:", ''] + runs.map { |run| run_line(run) }
              end
      lines.push('', "ruby-prof #{report['ruby_prof']}, reloaded #{count(report['reloaded_files'], 'file')}.")
      if report['window']
        lines << 'The Profiling Results window is open in SketchUp.'
      elsif show_window
        lines << 'The Profiling Results window opens only for a single run.'
      end
      lines.concat(load_errors(report))
      lines.concat(output(report))
      lines.join("\n")
    end

    # @return [Array<String>] all the figures of a single run
    def self.run_details(run)
      name = run['test'] || 'the code'
      return ["#{name} failed: #{run['error']}", *run['backtrace'].map { |line| "  #{line}" }] if run['error']

      summary = run['summary']
      lines = ["Profiled #{name}: #{duration(run['time'])}"]
      # ruby-prof versions older than SpeedUp's summary give no figures.
      return lines << 'This ruby-prof gives no summary. Pass show_window for its reports.' unless summary

      total = summary['total']
      lines[0] += " (#{summary['measure_mode']}; the profiler itself adds to the time)"
      lines.push('', 'By extension:')
      summary['extensions'].each do |extension|
        lines << "  #{extension['name'] || 'Other code'}: #{share(extension['time'], total)}"
      end
      lines.push('', 'Hot path, down to the method that takes the most time itself, and what it calls:')
      summary['hot_path'].each { |call| lines << hot_path_line(call, total) }
      unless summary['api_calls'].empty?
        lines.push('', 'Slowest calls to the SketchUp API:')
        summary['api_calls'].each { |call| lines << api_call_line(call, total) }
      end
      lines
    end

    PROFILED_BLOCK = '(the profiled block)'.freeze

    def self.hot_path_line(call, total)
      indent = '  ' * (call['depth'] + 1)
      # Calls left out of the middle of a long path. See speedup_runner.rb.
      return "#{indent}... #{count(call['skipped'], 'call')} left out" if call['skipped']

      name = call['method'] || PROFILED_BLOCK
      line = "#{indent}#{name}: #{share(call['time'], total)}, " \
             "self #{duration(call['self_time'])}, #{count(call['calls'], 'call')}"
      line += " #{location(call)}" if call['file']
      line += '  <- hot spot' if call['hot']
      line
    end

    def self.api_call_line(call, total)
      caller = call['caller'] || PROFILED_BLOCK
      caller += " (#{call['caller_extension']})" if call['caller_extension']
      line = "  #{call['method']}: #{share(call['time'], total)}, #{count(call['calls'], 'call')}, " \
             "from #{caller}"
      line += " #{location(call)}" if call['file']
      line += ', including the block it ran' if call['ran_block']
      line
    end

    # @return [String] one line for a run among several
    def self.run_line(run)
      return "  #{run['test']}: failed: #{run['error']}" if run['error']

      line = "  #{run['test']}: #{duration(run['time'])}"
      hot = run['summary'] && run['summary']['hot_path'].find { |call| call['hot'] }
      if hot
        line += ", hot spot #{hot['method'] || PROFILED_BLOCK} #{share(hot['time'], run['summary']['total'])}"
      end
      line
    end

    def self.benchmark_report(report)
      repeat = report['repeat']
      heading = "Benchmarked #{count(report['benchmarks'].size, 'profile test class', 'profile test classes')}"
      heading += repeat > 1 ? ", each test #{repeat} times. Median (shortest to longest):" : ':'
      lines = [heading]
      report['benchmarks'].each do |benchmark|
        lines.push('', benchmark['name'])
        if benchmark['error']
          lines << "  failed: #{benchmark['error']}"
          lines.concat(benchmark['backtrace'].map { |line| "    #{line}" })
          next
        end
        benchmark['tests'].each { |test| lines << "  #{test['test']}: #{times(test['seconds'])}" }
      end
      lines.push('', "Reloaded #{count(report['reloaded_files'], 'file')}.")
      lines.concat(load_errors(report))
      # Leaves out what the run printed, which is SpeedUp's table of the same
      # times.
      lines.join("\n")
    end

    # @param [Array<Float>] seconds
    def self.times(seconds)
      return duration(seconds.first) if seconds.size == 1

      "#{duration(BenchmarkChart.median(seconds))} (#{duration(seconds.min)} to #{duration(seconds.max)})"
    end

    def self.load_errors(report)
      errors = report['load_errors'] || []
      return [] if errors.empty?

      ['', 'Files that failed to load:'] +
        errors.map { |error| "  #{shorter(error['file'])}: #{error['error']}" }
    end

    def self.output(report)
      text = report['output'].to_s.strip
      text.empty? ? [] : ['', 'Output:', text]
    end

    # @param [Float] seconds
    def self.duration(seconds)
      return format('%.2f s', seconds) if seconds >= 1
      return format('%.1f ms', seconds * 1000) if seconds >= 0.001

      format('%.3f ms', seconds * 1000)
    end

    # The time, and its share of the total.
    def self.share(seconds, total)
      percent = total.positive? ? (seconds / total * 100).round : 0
      "#{duration(seconds)} (#{percent}%)"
    end

    def self.location(call)
      "at #{shorter(call['file'])}:#{call['line']}"
    end

    # A path in the project, relative to it. Others as they are.
    def self.shorter(path)
      return path if path.nil?

      project = "#{Dir.pwd}/"
      path.downcase.start_with?(project.downcase) ? path[project.size..] : path
    end

    # @param [Integer] number
    # @param [String] noun
    # @param [String] plural
    def self.count(number, noun, plural = "#{noun}s")
      "#{number} #{number == 1 ? noun : plural}"
    end

    # Relative to the project. On Windows, also accepts Git Bash style paths,
    # which Ruby would otherwise read as C:/c/Users/...
    def self.expand_path(path)
      path = path.sub(%r{\A/([a-zA-Z])(?=/|\z)}, '\1:') if Gem.win_platform?
      File.expand_path(path)
    end

    def self.test_report(report)
      counts = report['counts']
      summary = %w[passed failed error skipped].map { |state| "#{counts[state]} #{state}" if counts[state] }.compact
      lines = ["#{report['tests']} tests: #{summary.join(', ')} " \
               "(#{report['seconds']} s, seed #{report['seed']}, reloaded #{report['reloaded_files']} files)"]
      report['problems'].each do |problem|
        lines << ''
        lines << "#{problem['status'].upcase}: #{problem['test']}"
        problem['failures'].each do |failure|
          lines << "  #{failure['location']}"
          lines.concat(failure['message'].to_s.lines.map { |line| "  #{line.chomp}" })
        end
      end
      # TestUp runs quietly, so this is what the tests printed, and warnings
      # such as test files that failed to load.
      unless report['output'].strip.empty?
        lines << ''
        lines << 'Output:'
        lines << report['output']
      end
      lines.push('', report['hint']) if report['hint']
      lines.join("\n")
    end

    def self.error_text(response)
      ([response['error']] + response['backtrace'].map { |line| "  #{line}" }).join("\n")
    end

  end
end

SketchUpBridge::MCPServer.run
