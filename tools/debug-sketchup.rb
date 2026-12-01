# Helper script to launch SketchUp with Ruby debugging enabled.
#
#   ruby tools/debug-sketchup.rb <version> [port] [--bridge] [--bridge-port PORT]
#
# The version may be given as either `2026` or `26`.
#
# `--bridge` also starts the eval bridge in tools/sketchup-bridge, which lets
# an AI agent run Ruby in SketchUp. See tools/sketchup-bridge/README.md.
#
# `--bridge-port PORT` starts the bridge on another port than 7200, so that it
# can run next to the bridge of another SketchUp instance. Give that instance
# its own debugger port as well.
#
# SketchUp is launched with `-RubyStartup` pointing at
# tools/su_debug_bootstrap.rb, which starts the `debug` gem's server, and with
# the port passed via `-RubyStartupArg`. VSCode then attaches to it over the
# Debug Adapter Protocol. See DEBUGGING.md.
#
# Using `-RubyStartup` means nothing has to be installed into SketchUp's Plugins
# folder. Note that SketchUp runs the `-RubyStartup` file *after* it has loaded
# extensions, so this cannot be used to debug extension startup - see
# DEBUGGING.md for that case.
#
# The debugger requires SketchUp 2024 or newer. For older versions use a commit
# from before this project dropped support for them; those need
# SURubyDebugger.dll/dylib and the `rdebug-ide` protocol instead.
#
# With `--bridge`, SketchUp 2019 to 2023 are started with the bridge only.
# SketchUp 2014 to 2018 can't run the bridge's code, and are started with a
# smaller bridge written for their Ruby, in tools/sketchup-bridge/legacy.

# The oldest version that bundles the `debug` gem.
OLDEST_WITH_DEBUGGER = 2024

# The oldest version with a Ruby that runs the bridge's code, which is Ruby 2.5.
OLDEST_WITH_BRIDGE = 2019

# The first version with Ruby 2.0, which the code of the legacy bridge in
# sketchup-bridge/legacy needs.
OLDEST_WITH_LEGACY_BRIDGE = 2014

# Only used to tell the user which port to expect. Each bridge sets its own
# default port, in sketchup-bridge/server.rb and sketchup-bridge/legacy/server.rb.
BRIDGE_PORT = 7200
LEGACY_BRIDGE_PORT = 7201

# The bridge listens on the port in this environment variable, and its client
# connects to it. Keep in sync with sketchup-bridge/server.rb and
# sketchup-bridge/client.rb.
BRIDGE_PORT_VARIABLE = 'SKETCHUP_BRIDGE_PORT'.freeze
PORTS = (1..65_535).freeze

USAGE = 'Usage: ruby tools/debug-sketchup.rb <version> [port] [--bridge] [--bridge-port PORT]'.freeze

# Avoid 7000: macOS AirPlay Receiver listens there, and 7000-7009 is the
# registered AFS range, so the debug server cannot bind it.
DEFAULT_PORT = '7150'

bridge_port = nil
bridge_port_source = '--bridge-port'
bridge_port_index = ARGV.index('--bridge-port')
bridge_port = ARGV.slice!(bridge_port_index, 2)[1].to_s if bridge_port_index
# Asking for a port asks for the bridge.
bridge = !ARGV.delete('--bridge').nil? || !bridge_port.nil?
# An empty variable counts as one that is not set.
if bridge && bridge_port.nil? && !ENV[BRIDGE_PORT_VARIABLE].to_s.empty?
  bridge_port = ENV[BRIDGE_PORT_VARIABLE]
  bridge_port_source = "The environment variable #{BRIDGE_PORT_VARIABLE}"
end
if bridge_port && !(bridge_port.match?(/\A\d+\z/) && PORTS.cover?(bridge_port.to_i))
  warn "#{bridge_port_source} must be a port number from #{PORTS.min} to #{PORTS.max}, " \
       "and is #{bridge_port.inspect}."
  exit(1)
end
raw_version = ARGV[0].to_s
port = (ARGV[1] || ENV['RUBY_DEBUG_PORT'] || DEFAULT_PORT).to_s

if raw_version.empty?
  warn USAGE
  exit(1)
end

# Accept both `2026` and `26`.
year = raw_version.length <= 2 ? "20#{raw_version}" : raw_version
version = year.to_i

debugger = version >= OLDEST_WITH_DEBUGGER
legacy_bridge = bridge && version < OLDEST_WITH_BRIDGE
unless debugger || (bridge && version >= OLDEST_WITH_LEGACY_BRIDGE)
  warn "SketchUp #{year} is not supported. The debugger requires SketchUp " \
       "#{OLDEST_WITH_DEBUGGER} or newer, because older versions do not bundle " \
       "the `debug` gem. With `--bridge`, SketchUp #{OLDEST_WITH_LEGACY_BRIDGE} " \
       'or newer is started without the debugger.'
  exit(1)
end
if legacy_bridge && bridge_port_index
  warn "SketchUp #{year} is started with the legacy bridge, which always " \
       "listens on port #{LEGACY_BRIDGE_PORT}."
  exit(1)
end

# SketchUp runs only one -RubyStartup file, so the bridge's server loads the
# debug bootstrap itself.
startup = if legacy_bridge
            File.expand_path('sketchup-bridge/legacy/server.rb', __dir__)
          elsif bridge
            File.expand_path('sketchup-bridge/server.rb', __dir__)
          else
            File.expand_path('su_debug_bootstrap.rb', __dir__)
          end
unless File.exist?(startup)
  warn "Could not find the startup file at: #{startup}"
  exit(1)
end

mac = RUBY_PLATFORM.include?('darwin')

if mac
  # The installer default is /Applications, but macOS also allows a per-user
  # install under ~/Applications, which is what a locked down machine may end up
  # with. Prefer the system location when both exist.
  candidates = [
    "/Applications/SketchUp #{year}/SketchUp.app",
    File.expand_path("~/Applications/SketchUp #{year}/SketchUp.app")
  ]
  sketchup = candidates.find { |path| File.exist?(path) } || candidates.first
else
  program_files_32 = ENV['ProgramFiles(x86)'] || 'C:/Program Files (x86)'
  program_files_64 = ENV['ProgramW6432'] || 'C:/Program Files'

  relative = "SketchUp/SketchUp #{year}"
  # SketchUp 2025 and newer use a nested folder structure.
  relative = File.join(relative, 'SketchUp') if version >= 2025
  relative = File.join(relative, 'SketchUp.exe')

  sketchup_64 = File.join(program_files_64, relative)
  sketchup_32 = File.join(program_files_32, relative)
  sketchup = File.exist?(sketchup_64) ? sketchup_64 : sketchup_32
end

unless File.exist?(sketchup)
  warn "Could not find SketchUp #{year} at: #{sketchup}"
  exit(1)
end

if debugger
  puts "Launching SketchUp #{year} with the debugger listening on port #{port}."
  puts 'Attach with the "Attach to SketchUp" launch configuration.'
else
  puts "Launching SketchUp #{year} without the debugger, which requires " \
       "SketchUp #{OLDEST_WITH_DEBUGGER} or newer."
end
if legacy_bridge
  puts "The legacy eval bridge will listen on port #{LEGACY_BRIDGE_PORT}."
elsif bridge
  puts "The eval bridge will listen on port #{bridge_port || BRIDGE_PORT}."
end

arguments = ['-RubyStartup', startup]
# The port is passed in Ruby's ARGV via -RubyStartupArg rather than in the
# environment, so it does not matter how SketchUp gets launched. Without a port
# the debug bootstrap does nothing.
arguments.push('-RubyStartupArg', "su_debug:port=#{port}") if debugger

# The port of the bridge is passed in the environment, because SketchUp only
# honours the last -RubyStartupArg, and whatever else reads that argument
# expects the debugger's options alone.
environment = {}
environment[BRIDGE_PORT_VARIABLE] = bridge_port if bridge_port && !legacy_bridge

# Pass arguments as an array so paths containing spaces need no quoting.
if mac
  # SketchUp has to be launched through `open`. Running the binary inside the app
  # bundle directly does not run the `-RubyStartup` file at all. Arguments must
  # come after `--args`, or `open` interprets them itself, and `-n` forces a new
  # instance - without it `open` just activates an instance that is already
  # running and silently drops the arguments.
  #
  # DYLD_LIBRARY_PATH works around SKEXT-5430. The bundled debug gem's native
  # extension is linked against a libruby path that SketchUp's packaging removes,
  # so it fails to load unless dyld is pointed at the framework directory, which
  # holds a matching `libruby.<major>.<minor>.dylib` symlink. Using
  # `Versions/Current` keeps this independent of the Ruby version. That directory
  # contains only `Ruby` and those symlinks, so nothing else can be shadowed.
  #
  # It has to be passed via `--env` because `open` strips `DYLD_*` from the
  # inherited environment. `--env` requires macOS 13 or newer.
  #
  # Wait for `open` with `system` rather than letting it run detached. `open`
  # returns as soon as it has handed the request to LaunchServices, so there is
  # nothing to gain from backgrounding it - and doing so is a race: this script
  # would exit immediately, and a caller that reaps the process group when the
  # command finishes, such as a VSCode task, then kills `open` before it ever
  # starts SketchUp. Nothing launches and nothing reports an error. Once
  # LaunchServices has taken over, SketchUp is reparented to launchd and is
  # unaffected by anything happening to this script.
  ruby_framework = File.join(sketchup, 'Contents/Frameworks/Ruby.framework/Versions/Current')
  environment['DYLD_LIBRARY_PATH'] = ruby_framework
  variables = environment.flat_map { |name, value| ['--env', "#{name}=#{value}"] }
  launched = system('open', '-n', '-a', sketchup, *variables, '--args', *arguments)
  unless launched
    warn "`open` failed to launch SketchUp #{year}."
    exit(1)
  end
else
  spawn(environment, sketchup, *arguments)
end
