# SketchUp bridge

Lets an AI agent, such as Claude Code, run Ruby inside a running SketchUp instance, so that it can check how the API actually behaves, inspect the model, and try out changes, rather than guessing.

It is a development tool, for use while working on an extension. Nothing here is part of the extension itself.

## Prerequisites

- **Ruby 2.7 or newer on `PATH`**, for the launcher and the MCP server. No gems are needed.
- **SketchUp 2019 or newer.** From SketchUp 2024 the launcher starts the debugger along with the bridge. Older versions don't bundle the `debug` gem that needs, so they are started with the bridge only. SketchUp 2014 to 2018 get the [legacy bridge](#legacy-bridge) instead, which only runs code.
- **Your extension, loaded by SketchUp when it starts**, from the source folder you work in. The recommended way is [Extension Sources](https://extensions.sketchup.com/extension/a9f18009-29cc-4c43-a0a7-e018e7a6563b/extension-sources): install it from the Extension Warehouse, and add the folder that holds your extension's registration file, such as this project's `src`, in its dialog. Its source code is [on GitHub](https://github.com/thomthom/extension-sources). Any other way of loading the extension works too. The bridge only looks at whether it is loaded.
- **For `run_tests`: [TestUp](https://github.com/SketchUp/testup-2) 2.6 or newer**, also loaded when SketchUp starts. Install the RBZ from its [Releases page](https://github.com/SketchUp/testup-2/releases). Or clone the repository, set it up from source as TestUp's README describes, and add the clone's `src` folder in Extension Sources.
- **For `find_profile_tests`, `run_profile` and `run_benchmark`: [SpeedUp](https://github.com/SketchUp/speedup) 0.4.0 or newer**, also loaded when SketchUp starts. Clone the repository, and add the clone's `src` folder in Extension Sources. Profiling also needs ruby-prof, which SpeedUp installs: choose SpeedUp > Setup once in each SketchUp version. It is in the Extensions > Developer menu, or the Extensions menu before SketchUp 2021.1.

When TestUp, SpeedUp or the extension isn't loaded, the tools say so, and give these steps. An agent is told to guide you through them, and to ask before it does anything itself. It may offer to clone a repository. It is told not to edit your Extension Sources list or other SketchUp settings.

**Trying it before setting up.** The agent can load TestUp or your extension into the running instance with `evaluate_ruby`, for instance `$LOAD_PATH << 'C:/path/to/testup-2/src'; require 'testup'`. That lasts until SketchUp closes, and has to be done again every time. It is for a first try, and no replacement for the setup above.

## Setup

1. Start SketchUp with the bridge, using the **Launch SketchUp for debugging, with AI agent bridge** task, or:

   ```sh
   ruby tools/debug-sketchup.rb 2026 --bridge
   ```

   The Ruby Console shows `SketchUp bridge: listening on 127.0.0.1:7200`. From SketchUp 2024 the debugger is started as well, so you can still attach to SketchUp as described in [DEBUGGING.md](../../DEBUGGING.md).

   The viewport gets an orange frame with the text "AI agent may change this model". See [Whose model it is](#whose-model-it-is).

2. Start your AI agent in the project. Claude Code reads `.mcp.json`, and asks whether to enable the `sketchup-bridge` MCP server. For another agent, register `ruby tools/sketchup-bridge/mcp_server.rb` as an MCP server that runs over stdio, with the project as its working directory. The agent then has these tools: `evaluate_ruby`, `run_tests` for running TestUp tests, and `find_profile_tests`, `run_profile` and `run_benchmark` for profiling with SpeedUp.

The agent can be started before or after SketchUp. If SketchUp isn't running, the tool reports that instead of failing. So far the bridge has only been used with Claude Code.

## From a terminal

`client.rb` sends code to the bridge and prints the result:

```sh
ruby tools/sketchup-bridge/client.rb "Sketchup.active_model.entities.size"
ruby tools/sketchup-bridge/client.rb < script.rb
ruby tools/sketchup-bridge/client.rb --description "Counting the entities" "Sketchup.active_model.entities.size"
```

On an error it prints the message and backtrace to stderr, and exits with status 1.

`--description` is optional. It is what the frame in the viewport shows while the code runs; see [Whose model it is](#whose-model-it-is).

## A second SketchUp instance

Each bridge listens on its own port. To run a second instance with the bridge, give it another port, and its own debugger port:

```sh
ruby tools/debug-sketchup.rb 2026 7151 --bridge-port 7203
ruby tools/sketchup-bridge/client.rb --port 7203 "Sketchup.version"
```

An agent can use this to work in an instance of its own while you work in yours.

The MCP server talks to the port in the environment variable `SKETCHUP_BRIDGE_PORT`, and `client.rb` does too when it gets no `--port`. A second entry in `.mcp.json` with that variable set gives the agent the tools for the second instance. With the variable set, `--bridge` alone starts the bridge on that port.

The [legacy bridge](#legacy-bridge) always listens on port 7201.

## How the code runs

- On SketchUp's main thread, at top level, like the Ruby Console. Local variables persist between calls.
- The value of the last expression is returned as `inspect` shows it. Anything written to `$stdout` or `$stderr` while the code runs is returned with it, instead of appearing in the Ruby Console.
- SketchUp is frozen until the code finishes.
- Exceptions are reported back, including syntax errors, and `exit` doesn't close SketchUp.

## Whose model it is

The SketchUp instance that the bridge runs in looks like any other, and you can work in it. But code sent through the bridge runs in whatever model is active, and tests may clear it. Two things guard against a model of your own getting in the way.

**A frame in the viewport, for you.** While the bridge is running, the viewport has a thin orange frame, and one line of text at the top. It is there so that you don't open your own work in that instance by mistake. It is an overlay, named **SketchUp Bridge** in the Overlays panel, and it is added to every model you create or open. You can switch it off there, for instance when it is in the way of what you are testing. It then stays off in the models you create or open afterwards, and comes back the next time SketchUp is started with the bridge. An instance started without `--bridge` never shows it.

**A status line on the frame, for you.** At the bottom of the frame is a second line of text, which says what the agent is doing in SketchUp. While code from the bridge runs, it shows what the agent said the code is for, such as "Checking the face normals of the cube…". SketchUp is frozen for as long as that takes, and this tells you why. Afterwards it shows what ran last, and when: "Finished 14:33: Checking the face normals of the cube". For a test run it names the suite, and afterwards how the tests went: "Finished 14:33: Cube Example tests, 5 passed, 1 failed". The SpeedUp tools say what is being profiled or benchmarked, and afterwards how many runs there were. When the code raised an error, it says "Failed" in place of "Finished". Code that came with no description shows as "Running code". A text that is wider than the viewport is cut off. With several models open, the line is on the frame of the model the code ran in. It is part of the frame, so switching the frame off switches it off too.

**A notice in every reply, for the agent.** Every reply says which model is active: its file, or that it hasn't been saved to one, and whether it has unsaved changes.

**A refusal when the model was switched.** When the active model is not the one the previous call left, the bridge doesn't run the code. It replies that the model was switched, and that the user should be asked first. That happens when a model was created, opened or switched to outside the bridge, which is what it looks like when you open a model of your own. Only that one call is refused: the same code runs when it is sent again, so tell the agent to go on if the model is one it may work in. `run_tests` goes on refusing until it is told that the model is accepted, and so do `run_profile` and `run_benchmark` for profile tests. A model that the code itself creates, opens or closes is never refused, so the agent can still work with several models.

## Running TestUp tests

`run_tests` runs a [TestUp](https://github.com/SketchUp/testup-2) test suite in SketchUp, and reports each failure, error and skip with its message and location. It needs TestUp 2.6 or newer loaded in that instance; see [Prerequisites](#prerequisites). It doesn't need TestUp's window, and doesn't install any gems. The frame in the viewport says which suite is running, and afterwards how it went.

- **Suite:** the folder holding the `TC_*.rb` files, such as `tests/Cube Example`.
- **Tests:** test cases or single tests, such as `TC_Main` or `TC_Main#test_create_cube`, with or without their namespace. By default the whole suite runs. A name that matches no test is reported as an error.
- **Reload:** folders or files of extension code to `load` again before running, such as `src/ex_hello_cube`. TestUp loads the test files again on every run, but not the code they test, so without this the tests keep running against the code SketchUp loaded at startup. The extension has to be loaded already. `run_tests` checks that Ruby has loaded code from these folders, however it got loaded, and says how to set the extension up when it hasn't. Without `reload` it can't tell which extension the tests are for. If tests then fail on a constant or a file that isn't found, the result adds a hint to pass the extension's folder here.
- **Seed:** the Minitest seed, which is reported with every run, so that an order-dependent failure can be repeated.

Tests run in the active model, and many start by clearing it. So `run_tests` refuses to run in two cases, and the agent is told to ask you before overriding the refusal:

- **The model has unsaved changes**, unless the only changes since the previous run were made by tests, profile tests or benchmarks. Overridden with `discard_model_changes`.
- **The model was created, opened or switched to outside the bridge**, even when it has no unsaved changes. A model you opened from a file would be emptied in SketchUp, and saving it after that would lose its contents. Overridden with `accept_switched_model`, once for that model. Unlike `evaluate_ruby`, sending the same call again doesn't override it.

A test that opens a model file, while the current one has unsaved changes, makes SketchUp ask whether to save them. SketchUp is frozen until that is answered. Tests usually close the model first, with `model.close(true)`.

## Profiling with SpeedUp

Three tools work with [SpeedUp](https://github.com/SketchUp/speedup), which profiles Ruby code in SketchUp with ruby-prof. They need SpeedUp 0.4.0 or newer loaded in that instance; see [Prerequisites](#prerequisites). An extension's profile tests are classes derived from `SpeedUp::ProfileTest`, in `PR_*.rb` files, with a `profile_` method for each test.

- **`find_profile_tests`** lists the profile test classes in a folder and its subfolders, and the tests of each. It loads the files to find them.
- **`run_profile`** profiles profile tests, or Ruby code given in `code`. A single run reports its time per extension, the hot path down to the method that takes the most time itself, what that method calls, and the slowest calls to the SketchUp API, with where they were called from. Several runs report one line each, with the time and the hot spot.
- **`run_benchmark`** runs every test of profile test classes without profiling them, and reports how long each took. With `repeat`, each test runs that many times, and the result gives the median, the shortest and the longest time.

Tests are named like `PR_Mesh` or `PR_Mesh#profile_subdivide`, with or without their namespace, and with or without the `profile_` prefix. Without names, every class in the folder runs. The test files are loaded again on every run, and `reload` loads the extension's code again, as for `run_tests`. Loading a file again doesn't remove what it no longer defines, so a profile test class or test that you rename or delete is still found, and still runs, until SketchUp is restarted.

The results are text, with the figures. When you ask for a chart, `run_profile` and `run_benchmark` also return one, as HTML, and the agent is told to show it in the conversation as it is. Each chart is the same every time:

- **A profile** of a single run shows the hot path as bars of self time and time in calls, in percent of the run, with the hot spot marked.
- **A benchmark** shows a bar for the time of each test. With `repeat`, the bar is the median, with a line from the shortest to the longest time. When every test is marked with SpeedUp's `compare`, which names its group and its variant, the tests of a group stand side by side, with a color for each variant. That is for up to eight variants; with more, the chart has a bar for each test.

With `show_window`, `run_profile` also opens SpeedUp's Profiling Results window in SketchUp, with its reports, such as the flame graph. That is for a single run only, and the agent is told to use it only when you ask.

Profile tests and benchmarks are refused in the same cases as tests, with the same overrides; see [Running TestUp tests](#running-testup-tests). A run of any of these tools, or of `run_tests`, counts as the previous run for the others. Code given to `run_profile` is not refused for unsaved changes, because it runs the way `evaluate_ruby` runs code: at top level, where it can use the local variables of earlier calls. Like `evaluate_ruby`, it is refused once after the model was switched. Its profile begins with the code itself, as when `SpeedUp.profile` is called from the Ruby Console, and its lines show as `(bridge):1` and so on.

## Legacy bridge

SketchUp 2014 to 2018 have a Ruby that is too old for the bridge's code, so the launcher starts them with a smaller bridge of their own. It is for looking into how an old version behaves, such as a crash that only happens there.

```sh
ruby tools/debug-sketchup.rb 2014 --bridge
ruby tools/sketchup-bridge/legacy/client.rb "Sketchup.version"
ruby tools/sketchup-bridge/legacy/client.rb < script.rb
ruby tools/sketchup-bridge/legacy/client.rb --timeout 60 < script.rb
```

The Ruby Console shows `SketchUp legacy bridge: listening on 127.0.0.1:7201`. It listens on its own port, so it can run next to the bridge in a newer SketchUp, to compare the two.

Code runs the way [How the code runs](#how-the-code-runs) describes. The [protocol](#protocol) is the same on port 7201, except that the reply has no `model` and `model_changed`, and that a description line is run as the comment it is. Everything else is left out:

- **None of what [Whose model it is](#whose-model-it-is) describes.** There is no frame in the viewport, no notice of which model is active, and no refusal when the model was switched. Code runs in whatever model is active, so only use it in a SketchUp instance without work of your own.
- **No MCP tools, and no `run_tests`.** The agent uses `legacy/client.rb` from a terminal.

**Narrowing down a crash.** A crash takes the Ruby Console with it, so the bridge writes every request to a log file before it runs it, and whether it returned or raised afterwards. The file is `sketchup-bridge-legacy.log` in the temporary folder. The Ruby Console shows its full path when the bridge starts, and `SketchUpBridge::Legacy::LOG_PATH` returns it. Code sent through the bridge can add lines to it with `SketchUpBridge::Legacy.log('before commit')`. The file is appended to and never emptied, so delete it when it has grown.

The client's exit status tells how a call ended. The time limit is 20 seconds, unless `--timeout` says otherwise.

| Status | Meaning                                                                |
| ------ | ---------------------------------------------------------------------- |
| 0      | The code returned                                                      |
| 1      | The code raised an error                                               |
| 2      | No bridge is listening                                                 |
| 3      | The connection closed without a reply, so SketchUp most likely crashed |
| 4      | No reply within the time limit                                         |

Code that never returns stops the bridge, and SketchUp has to be restarted. That includes a call that SketchUp abandons without an error, as SketchUp 2014 does with `start_operation` when a model observer removes itself in `onTransactionStart`. So send one step per call, and the log shows which step was the last.

The legacy bridge has been used on Windows only, in SketchUp 2014 and 2018.

## Files

| File                 | Runs in   | Purpose                                                                              |
| -------------------- | --------- | ------------------------------------------------------------------------------------ |
| `server.rb`          | SketchUp  | Listens for code and evaluates it                                                    |
| `model_watch.rb`     | SketchUp  | Keeps track of which model is active, for the notice in every reply                  |
| `overlay.rb`         | SketchUp  | The frame in the viewport                                                            |
| `status.rb`          | SketchUp  | What the frame says the agent is doing, or did last                                  |
| `mcp_server.rb`      | The agent | Provides the MCP tools, through the bridge                                           |
| `run_tests.rb`       | SketchUp  | The part of `run_tests` that runs inside SketchUp; loaded again on every run         |
| `speedup_runner.rb`  | SketchUp  | The part of the SpeedUp tools that runs inside SketchUp; loaded again on every run   |
| `model_guard.rb`     | SketchUp  | Refuses tests, profile tests and benchmarks in a model that may hold the user's work |
| `extension_code.rb`  | SketchUp  | Checks that the extension is loaded, and loads its code again for `reload`           |
| `setup_help.rb`      | SketchUp  | What the tools tell the agent when something they need isn't loaded                  |
| `profile_chart.rb`   | The agent | The chart of a profile run that `run_profile` returns                                |
| `benchmark_chart.rb` | The agent | The chart of a benchmark that `run_benchmark` returns                                |
| `client.rb`          | Terminal  | Sends code from the command line; used by `mcp_server.rb`                            |
| `legacy/server.rb`   | SketchUp  | The legacy bridge, for SketchUp 2014 to 2018                                         |
| `legacy/client.rb`   | Terminal  | Sends code to the legacy bridge from the command line                                |

## Protocol

Connect to `127.0.0.1:7200`, or to the port the bridge was started on, send the code as UTF-8, then close the sending side of the connection. The bridge replies with one JSON object and closes the connection:

```json
{ "success": true, "result": "42", "output": "hello\n", "model": { "title": "", "path": "", "modified": false }, "model_changed": false }
{ "success": false, "error": "NameError: undefined local variable or method 'x' for main", "backtrace": ["(bridge):1:in '<main>'"], "output": "", "model": { "title": "", "path": "", "modified": false }, "model_changed": false }
{ "success": false, "error": "Not run: the active model in SketchUp is not the one the previous request left. ...", "backtrace": [], "output": "", "model": { "title": "House", "path": "C:\\Models\\House.skp", "modified": true }, "model_changed": true }
```

- `model` describes the active model once the code has run. `title` and `path` are empty for a model that hasn't been saved to a file, and `modified` tells whether it has unsaved changes. It is `null` when no model is open, which can happen on macOS.
- `model_changed` is `true` when the active model is not the one the previous request left, so when it was created, opened or switched to outside the bridge. The code is then not run: `success` is `false`, and `error` says why. It is `true` in one reply only, so the same request runs when it is sent again. The first request after SketchUp starts has nothing to compare with, and always gets `false`.
- A request that isn't valid, such as an HTTP request, gets neither.

The code can be preceded by one line that says what it is for:

```ruby
# bridge-description: Counting the entities
Sketchup.active_model.entities.size
```

The frame in the viewport shows that text while the code runs. The line is not part of the code, so the line after it is line 1 in a backtrace. Only the first line of the request is looked at, and it has to start exactly like that. The text is cut off after 80 characters. `client.rb` adds the line for `--description`, and the `evaluate_ruby` tool for its `description`. A bridge from before this was added, in a SketchUp instance that hasn't been restarted since, runs the line as the comment it is. Line numbers in its backtraces are then one too high.

Code that the bridge runs can replace the text shown afterwards, with `SketchUpBridge::Status.outcome = "..."`. The test runner and the SpeedUp tools do, to say how a run went. It isn't shown when the code goes on to raise an error.

`client.rb` prints the result to stdout as before, and the active model to stderr. The MCP tools end every result that comes from SketchUp with it.

Results and output are cut off at 50,000 characters. A connection that hasn't finished sending after 30 seconds is closed.

## Limitations

- **One instance per port.** A second SketchUp instance started with the bridge on the same port reports that the port is in use. See [A second SketchUp instance](#a-second-sketchup-instance).
- **Not while code is running.** The bridge doesn't answer while SketchUp is busy, including while a modal dialog is open.
- **The refusal is a question, not a lock.** After a model is switched, one call is refused, and the agent is told to ask you. Nothing stops the same call from being sent again.
- **The bridge can't tell who switched the model.** It only knows that it didn't happen while code from the bridge was running. A switch that such code sets off for later, with a timer for instance, counts as made outside the bridge.
- **The first request has nothing to compare with.** A model you open before the agent's first call is reported like any other, by its path, and code runs in it.
- **The status line says what the agent said.** The bridge shows the description it was sent, and doesn't check it against the code.
- **The status line shows a time, not an age.** "Finished 14:33" stays until the next call, so look at the clock to tell how long ago that was.
- **Every call draws the viewport once more**, to get the status line on screen before the code runs. That is a few milliseconds in a small model, and more in a heavy one. Not while the frame is switched off.
- **The frame isn't in images written with `view.write_image`.** SketchUp leaves overlays out of those, so a screenshot the agent takes that way doesn't show it.
- **Anyone on this machine can run code in SketchUp while the bridge is running.** It only listens on `127.0.0.1` and refuses HTTP requests, so other machines and web pages can't reach it, but there is no authentication. That's the same as the debugger, and the reason neither is started unless you ask for it.

## Why it works this way

SketchUp only runs one `-RubyStartup` file, so when the bridge is started, `server.rb` is that file and it loads the debugger's bootstrap itself.

SketchUp holds Ruby's global VM lock while it is idle, so Ruby threads in SketchUp barely run. Instead of a thread, the bridge uses a `UI.start_timer` on the main thread to check for connections without blocking, which is also where the SketchUp API has to be called from. That answers a request in a few tens of milliseconds, where a thread took seconds.

On Windows, up to SketchUp 2026, `Sketchup.active_model` is the same Ruby object after File > New or File > Open, and the observers on the previous model are gone. So the bridge counts the models that are created and opened, with an app observer, to tell that the model is another one. On macOS, and on Windows from SketchUp 2027, several models can be open, each with its own object, and comparing the objects tells when the user has switched between them.

SketchUp gives a newly added overlay the state that the previous overlay with the same id was left in. The bridge only switches the first frame on, which is how a frame you switched off stays off in the models that follow.

SketchUp doesn't draw the viewport while Ruby code runs. Asking for a redraw with `view.invalidate` before running the code is not enough: the redraw happens once the code is done, so the frame would show the previous status for the whole time SketchUp is frozen. The bridge calls `view.refresh` instead, which draws at once.
