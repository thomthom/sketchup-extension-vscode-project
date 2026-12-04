# The chart of a profile run that run_profile returns, as HTML, for the agent
# to show in the conversation as it is. Every chart is made the same way,
# instead of each agent designing its own.
#
# It shows the hot path as stacked bars of self time and time in calls, in
# percent of the run, with the hot spot marked. Milliseconds, call counts and
# locations are in the tooltips.

require 'cgi'
require 'json'

module SketchUpBridge
  module ProfileChart

    # More rows make the chart too tall to take in at a glance.
    MAX_ROWS = 12

    # Rows kept from the start of a path that is too long, above the gap.
    PATH_START = 2

    SELF_COLOR = '#2a78d6'.freeze
    CALLS_COLOR = '#a9cbf2'.freeze
    HOT_TINT = 'rgba(136, 5, 5, 0.22)'.freeze

    # @param [Hash] run a run of the SpeedUp runner's report, with a summary
    # @return [String, nil] nil when the run has no figures to chart
    def self.html(run)
      summary = run['summary']
      return nil if run['error'] || summary.nil? || summary['hot_path'].empty?

      total = summary['total'].to_f
      return nil unless total.positive?

      rows, left_out = chart_rows(summary['hot_path'])
      bars = rows.map { |row| bar(row, total) }
      name = run['test'] || 'the profiled code'
      page(name, bars, left_out)
    end

    # The path to the hot spot, and as many of its calls as fit. A path that
    # doesn't fit keeps its start and its end, with a gap between them. The
    # rows after the gap are indented one step past it, so that a deep path
    # leaves room for its bars.
    #
    # @param [Array<Hash>] rows the hot path from the runner
    # @return [Array] the rows, and how many of the hot spot's calls were left out
    def self.chart_rows(rows)
      hot = rows.index { |row| row['hot'] } || (rows.size - 1)
      path = rows[0..hot]
      calls = rows[(hot + 1)..]
      if path.size > MAX_ROWS
        kept_end = path.last(MAX_ROWS - PATH_START - 1)
        middle = path[PATH_START...(path.size - kept_end.size)]
        skipped = middle.sum { |row| row['skipped'] || 1 }
        gap = { 'skipped' => skipped, 'depth' => middle.first['depth'] }
        shift = kept_end.first['depth'] - (gap['depth'] + 1)
        kept_end = kept_end.map { |row| row.merge('depth' => row['depth'] - shift) }
        return [path.first(PATH_START) + [gap] + kept_end, calls.size]
      end

      room = MAX_ROWS - path.size
      [path + calls.first(room), [calls.size - room, 0].max]
    end

    def self.bar(row, total)
      if row['skipped']
        return { label: "… #{calls(row['skipped'])}", depth: row['depth'], gap: true }
      end

      name = row['method'] || '(the profiled block)'
      {
        label: short_name(name), name: name, depth: row['depth'], hot: row['hot'] ? true : false,
        total: percent(row['time'], total), self: percent(row['self_time'], total),
        total_ms: milliseconds(row['time']), self_ms: milliseconds(row['self_time']),
        calls: row['calls'], location: row['file'] && "#{File.basename(row['file'])}:#{row['line']}"
      }
    end

    # The class or module and the method, without the namespace it's in.
    def self.short_name(name)
      name.sub(/\A(?:[A-Z]\w*::)+/, '')
    end

    def self.percent(seconds, total)
      (seconds.to_f / total * 100).round(1)
    end

    def self.milliseconds(seconds)
      (seconds.to_f * 1000).round(3)
    end

    def self.page(name, bars, left_out)
      title = CGI.escapeHTML("Hot path of #{name}, in percent of the run")
      # Kept out of the HTML parser's way inside the script element.
      data = JSON.generate(bars).gsub('</', '<\/')
      height = (bars.size * 34) + 60
      note = left_out.positive? ? left_out_note(left_out) : ''
      <<~HTML
        <h2 class="sr-only">#{title}</h2>
        <div style="display: flex; gap: 16px; margin-bottom: 8px; font-size: 12px; color: var(--text-secondary);">
          <span style="display: flex; align-items: center; gap: 4px;"><span style="width: 10px; height: 10px; border-radius: 2px; background: #{SELF_COLOR};"></span>Self time</span>
          <span style="display: flex; align-items: center; gap: 4px;"><span style="width: 10px; height: 10px; border-radius: 2px; background: #{CALLS_COLOR};"></span>Time in calls</span>
          <span style="display: flex; align-items: center; gap: 4px;"><span style="padding: 0 4px; border-radius: 2px; background: #{HOT_TINT};">&#x1F525;</span>Hot spot</span>
        </div>
        <div style="position: relative; width: 100%; height: #{height}px;">
          <canvas id="hotPath" role="img" aria-label="#{title}">#{title}</canvas>
        </div>
        #{note}
        <script src="https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.js"></script>
        <script>
        (function () {
          const rows = #{data};
          const hot = rows.findIndex(r => r.hot);
          const root = document.documentElement;
          const css = getComputedStyle(root);
          const dark = root.dataset.mode ? root.dataset.mode === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches;
          const muted = css.getPropertyValue('--text-muted').trim() || '#898781';
          const ink = css.getPropertyValue('--text-secondary').trim() || '#52514e';
          const labels = rows.map(r => '\\u2007\\u2007'.repeat(r.depth) + r.label + (r.hot ? ' \\u{1F525}' : ''));
          const tint = {
            id: 'tint',
            beforeDatasetsDraw(chart) {
              if (hot < 0) return;
              const y = chart.scales.y;
              const h = rows.length > 1 ? y.getPixelForValue(1) - y.getPixelForValue(0) : chart.chartArea.height;
              chart.ctx.save();
              chart.ctx.fillStyle = '#{HOT_TINT}';
              chart.ctx.fillRect(0, y.getPixelForValue(hot) - h / 2, chart.chartArea.right, h);
              chart.ctx.restore();
            }
          };
          const ms = v => v.toFixed(3) + ' ms';
          new Chart(document.getElementById('hotPath'), {
            type: 'bar',
            plugins: [tint],
            data: {
              labels,
              datasets: [
                { label: 'Self time', data: rows.map(r => r.gap ? null : r.self), backgroundColor: '#{SELF_COLOR}', borderColor: dark ? '#151515' : '#fcfcfb', borderWidth: { right: 2 }, borderSkipped: false, barThickness: 20 },
                { label: 'Time in calls', data: rows.map(r => r.gap ? null : Math.max(r.total - r.self, 0)), backgroundColor: '#{CALLS_COLOR}', borderRadius: { topRight: 4, bottomRight: 4 }, borderSkipped: false, barThickness: 20 }
              ]
            },
            options: {
              indexAxis: 'y', responsive: true, maintainAspectRatio: false,
              interaction: { mode: 'index', axis: 'y', intersect: false },
              plugins: {
                legend: { display: false },
                tooltip: {
                  filter: item => !rows[item.dataIndex].gap,
                  callbacks: {
                    // The filter leaves no items when a gap row is hovered.
                    title: items => items.length ? rows[items[0].dataIndex].name : '',
                    label: item => {
                      const r = rows[item.dataIndex];
                      return item.datasetIndex === 0
                        ? 'Self: ' + r.self.toFixed(1) + '% (' + ms(r.self_ms) + ')'
                        : 'Total: ' + r.total.toFixed(1) + '% (' + ms(r.total_ms) + ')';
                    },
                    footer: items => {
                      if (!items.length) return [];
                      const r = rows[items[0].dataIndex];
                      return [r.calls + (r.calls === 1 ? ' call' : ' calls'), r.location].filter(Boolean);
                    }
                  }
                }
              },
              scales: {
                x: { stacked: true, min: 0, max: 100, ticks: { color: muted, callback: v => v + '%' }, grid: { color: dark ? '#2c2c2a' : '#e1e0d9' } },
                // Aligned left, so that the indent shows the depth of each call.
                y: { stacked: true, ticks: { color: ink, font: { size: 12 }, autoSkip: false, crossAlign: 'far' }, grid: { display: false } }
              }
            }
          });
        })();
        </script>
      HTML
    end

    def self.left_out_note(count)
      "<div style=\"font-size: 12px; color: var(--text-muted); margin-top: 6px;\">#{calls(count)} of the hot spot not shown</div>"
    end

    def self.calls(count)
      count == 1 ? '1 call' : "#{count} calls"
    end

  end
end
