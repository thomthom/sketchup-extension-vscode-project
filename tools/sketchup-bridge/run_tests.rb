# The part of the `run_tests` tool (mcp_server.rb) that runs inside SketchUp.
# It runs the tests with TestUp's API, and returns the results.
#
# mcp_server.rb `load`s this file through the bridge before every run, so
# changes to it take effect without restarting SketchUp. The result is written
# to $stdout as JSON, and everything else the run prints is captured, so that
# the JSON is the only output the bridge returns.

require 'json'
require 'stringio'

load File.join(__dir__, 'setup_help.rb')
load File.join(__dir__, 'extension_code.rb')
load File.join(__dir__, 'model_guard.rb')

module SketchUpBridge
  module RunTests

    # The first version with the `quiet` option, which returns results from
    # `TestUp::API.run_tests` outside of TestUp's window, and which raises an
    # error for test names that match nothing.
    TESTUP_VERSION = '2.6.0'

    # What to tell whoever runs the tests when TestUp, or the extension under
    # test, is not loaded in SketchUp. See setup_help.rb.
    module Setup

      TESTUP = 'https://github.com/SketchUp/testup-2'.freeze

      # @param [String] problem what is wrong with TestUp in this instance
      def self.testup(problem)
        <<~TEXT.strip
          #{problem}

          Setup, done once:
          1. Get TestUp #{TESTUP_VERSION} or newer from #{TESTUP}. Install the RBZ from its Releases page, or clone the repository and set it up from source, as its README describes.
          2. A clone has to be loaded when SketchUp starts. Recommended: #{SetupHelp::INSTALL}, and add the clone's `src` folder in its dialog.
          3. Restart SketchUp with the bridge.

          #{SetupHelp::AGENT}

          #{SetupHelp.workaround("$LOAD_PATH << '<the clone>/src'; require 'testup'")}
        TEXT
      end

      # How it shows when the extension under test isn't loaded and "reload"
      # wasn't given, so that there is no telling which extension that is.
      NOT_FOUND = /uninitialized constant|cannot load such file/.freeze

      HINT = 'A constant or a file was not found. If it belongs to the extension under test, that extension ' \
             "is not loaded in this SketchUp instance. Pass the extension's folder in `reload` to check: " \
             'the reply then says how to set it up.'.freeze

    end

    # @param [Hash] options
    #   "suite" - absolute path of the test suite folder.
    #   "tests" - test cases or tests to run: `TC_Foo`, `TC_Foo#test_bar`, with
    #             or without their namespace. All tests when empty.
    #   "reload" - absolute paths of files or folders to `load` first.
    #   "seed" - Minitest seed. Random when not given.
    #   "discard_model_changes" - run even if the model has unsaved changes.
    #   "accept_switched_model" - run even if the model became the active one
    #                             outside the bridge.
    def self.run(options)
      output = StringIO.new
      stdout = $stdout
      stderr = $stderr
      $stdout = output
      $stderr = output
      begin
        result = run_suite(options)
      rescue StandardError, ScriptError => error
        result = { error: "#{error.class}: #{error.message}", backtrace: error.backtrace.first(10) }
      ensure
        $stdout = stdout
        $stderr = stderr
      end
      result[:output] = output.string
      # A test file that requires the extension's code fails to load, and
      # TestUp prints why.
      result[:hint] ||= Setup::HINT if result[:error] && output.string.match?(Setup::NOT_FOUND)
      show_outcome(File.basename(options['suite'].to_s), result)
      $stdout.write(JSON.generate(result))
      nil
    end

    # Tells the user at SketchUp how the tests went, on the frame in the
    # viewport. An instance that was started before the bridge had this runs
    # the older server.rb until it is restarted.
    def self.show_outcome(suite, result)
      # By its full name: a bare `Status` would also find one that another
      # extension defined at top level.
      return unless defined?(SketchUpBridge::Status)

      counts = result[:counts]
      Status.outcome = if counts
                         states = %w[passed failed error skipped].select { |state| counts.key?(state) }
                         "#{suite} tests, #{states.map { |state| "#{counts[state]} #{state}" }.join(', ')}"
                       else
                         "#{suite} tests were not run"
                       end
    rescue StandardError
      # The results matter more than telling the user about them.
      nil
    end

    def self.run_suite(options)
      error = check_testup
      return { error: error } if error

      suite_path = options['suite']
      return { error: "No such test suite folder: #{suite_path}" } unless File.directory?(suite_path)

      error = ExtensionCode.check(options['reload'] || [])
      return { error: error } if error

      refusal = ModelGuard.refusal(Sketchup.active_model, options, 'Tests')
      return { refused: refusal } if refusal

      reloaded = ExtensionCode.reload(options['reload'] || [])

      suite = TestUp::API.discover_tests([suite_path]).first
      return { error: "No test cases found in #{suite_path}" } if suite.nil? || suite.test_cases.empty?

      tests = options['tests'] || []
      tests = tests.empty? ? suite.test_cases.map { |test_case| "#{test_case.title}#" } : full_names(suite, tests)

      seed = (options['seed'] || rand(1..0xFFFF)).to_i
      results = nil
      started = Time.now
      begin
        TestUp::API.run_tests(tests, title: suite.title, path: suite_path,
                                     options: { quiet: true, seed: seed }) { |test_suite| results = test_suite }
      rescue ArgumentError => error
        # Names that match no test. The message lists the suite's test cases.
        return { error: error.message }
      end
      seconds = Time.now - started

      ModelGuard.track(Sketchup.active_model)
      result = summarize(results, seed, seconds, reloaded)
      result[:hint] = Setup::HINT if not_found?(result[:problems])
      result
    end

    def self.check_testup
      unless defined?(TestUp::API)
        return Setup.testup('TestUp is not loaded in this SketchUp instance, and run_tests needs it.')
      end

      version = TestUp::PLUGIN_VERSION
      return nil if Gem::Version.new(version) >= Gem::Version.new(TESTUP_VERSION)

      Setup.testup("This SketchUp instance has TestUp #{version}, and run_tests needs #{TESTUP_VERSION} or newer.")
    end

    def self.not_found?(problems)
      problems.any? do |problem|
        problem[:failures].any? { |failure| failure[:message].to_s.match?(Setup::NOT_FOUND) }
      end
    end

    # TestUp needs the full name of a test case, including its namespace. This
    # adds the namespace to a name given without one, when exactly one test
    # case in the suite has that name. Anything else is passed on as it is, and
    # TestUp reports names that match nothing.
    def self.full_names(suite, tests)
      tests.map do |name|
        case_name, test_name = name.split('#', 2)
        matches = suite.test_cases.map(&:title).select { |title| title.end_with?("::#{case_name}") }
        case_name = matches.first if matches.size == 1
        "#{case_name}##{test_name}"
      end
    end

    # @param [TestUp::Report::TestSuite] results
    def self.summarize(results, seed, seconds, reloaded)
      counts = Hash.new(0)
      problems = []
      results.test_cases.each do |test_case|
        test_case.tests.each do |test|
          result = test.result
          state = if result.passed then 'passed'
                  elsif result.skipped then 'skipped'
                  elsif result.error then 'error'
                  else 'failed'
                  end
          counts[state] += 1
          next if state == 'passed'

          problems << {
            test: "#{test_case.title}##{test.title}",
            status: state,
            failures: result.failures.map { |failure| { message: failure.message, location: failure.location } }
          }
        end
      end
      {
        tests: counts.values.sum, counts: counts, seed: seed, seconds: seconds.round(3),
        reloaded_files: reloaded, problems: problems
      }
    end

  end
end
