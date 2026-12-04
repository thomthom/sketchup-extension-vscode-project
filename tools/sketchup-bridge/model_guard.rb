# Keeps tests, profile tests and benchmarks from running in a model that may
# hold the user's work, as they can clear the model. Changes that an earlier
# run made itself are fine to throw away; anything else might be the user's.
#
# Shared by the parts of the tools that run inside SketchUp, run_tests.rb and
# speedup_runner.rb, which load it again on every run. Its state is kept in the
# module, which outlives the reloads, so a run of one tool counts for the
# others.

module SketchUpBridge
  module ModelGuard

    # Notices changes to the model made after a run: by the user, or by code
    # sent through the bridge.
    class ChangeTracker < Sketchup::ModelObserver

      attr_accessor :changed

      def onTransactionCommit(_model)
        @changed = true
      end

      def onTransactionUndo(_model)
        @changed = true
      end

      def onTransactionRedo(_model)
        @changed = true
      end

    end

    # Why the runs can't go ahead in this model, or nil when they can.
    #
    # @param [Sketchup::Model] model
    # @param [Hash] options with "discard_model_changes" and
    #   "accept_switched_model"
    # @param [String] what what would run, such as "Tests"
    def self.refusal(model, options, what)
      if switched_model?
        unless options['accept_switched_model']
          return 'The active model was created, opened or switched to outside the bridge, most likely ' \
                 "by the user, so it may hold their work. #{what} can clear the model, so they were not " \
                 "run. Ask the user, then pass accept_switched_model if the #{what.downcase} may run in " \
                 'this model.'
        end
        ModelWatch.accept
      end
      return nil if options['discard_model_changes'] || safe_to_change?(model)

      'The model has unsaved changes that were not made by a previous run of tests, profile tests or ' \
        "benchmarks. #{what} can clear the model, so they were not run. Save the model, or pass " \
        'discard_model_changes if the changes can be lost.'
    end

    # server.rb keeps track of this. An instance that was started before the
    # bridge did so runs the older server.rb until it is restarted.
    def self.switched_model?
      defined?(SketchUpBridge::ModelWatch) && ModelWatch.unexpected?
    end

    def self.safe_to_change?(model)
      return true unless model.modified?

      @model.equal?(model) && @replacements == replacements && !@tracker.changed
    end

    # Starts noticing changes made after a run.
    #
    # @param [Sketchup::Model] model
    def self.track(model)
      @model.remove_observer(@tracker) if @tracker && @model.valid?
      @tracker = ChangeTracker.new
      model.add_observer(@tracker)
      # The tracker's callbacks would otherwise appear in profiles of code that
      # changes the model. SpeedUp 0.4.0 added SpeedUp.exclude.
      ::SpeedUp.exclude(ChangeTracker) if defined?(::SpeedUp) && ::SpeedUp.respond_to?(:exclude)
      @model = model
      @replacements = replacements
    end

    # How many models have been created or opened. On Windows, up to SketchUp
    # 2026, a new model is the same Ruby object as the one it replaced, but
    # without its observers, so the object and the tracker alone can't tell
    # that the model is another.
    def self.replacements
      defined?(SketchUpBridge::ModelWatch) ? ModelWatch.replacements : 0
    end

  end
end
