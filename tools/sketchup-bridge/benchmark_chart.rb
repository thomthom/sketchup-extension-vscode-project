# The chart of a benchmark that run_benchmark returns, as HTML, for the agent
# to show in the conversation as it is. Every chart is made the same way,
# instead of each agent designing its own.
#
# It shows a bar for the time of each test, with the time written next to it.
# When the tests ran several times, the bar is the median, and a line across
# it spans the shortest to the longest time.

require 'cgi'
require 'json'

module SketchUpBridge
  module BenchmarkChart

    BAR_COLOR = '#2a78d6'.freeze

    # @param [Hash] report the SpeedUp runner's report of a benchmark
    # @return [String, nil] nil when no test has a time to chart
    def self.html(report)
      benchmarks = report['benchmarks'].reject { |benchmark| benchmark['error'] }
      prefixes = class_prefixes(benchmarks.map { |benchmark| benchmark['name'] })
      bars = benchmarks.zip(prefixes).flat_map do |benchmark, prefix|
        benchmark['tests'].map { |test| bar(prefix, test) }
      end
      return nil if bars.empty?

      names = benchmarks.map { |benchmark| benchmark['name'] }.join(', ')
      page(names, bars, report['repeat'] > 1)
    end

    # @param [Array<Float>] seconds
    # @return [Float]
    def self.median(seconds)
      sorted = seconds.sort
      middle = sorted.size / 2
      sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    end

    # What goes before the test names in the labels. Test names alone are
    # ambiguous when there are several classes, and class names without their
    # namespace are ambiguous when two classes share one.
    #
    # @param [Array<String>] names the classes' full names
    # @return [Array<String>]
    def self.class_prefixes(names)
      return [''] * names.size if names.size < 2

      short = names.map { |name| name.split('::').last }
      prefixes = short.uniq.size == short.size ? short : names
      prefixes.map { |prefix| "#{prefix}#" }
    end

    def self.bar(prefix, test)
      seconds = test['seconds']
      label = prefix + test['test'].sub(/\Aprofile_/, '')
      { label: label, median: median(seconds), min: seconds.min, max: seconds.max }
    end

    def self.page(names, bars, repeated)
      title = CGI.escapeHTML("Benchmark of #{names}#{repeated ? ', median time of each test' : ''}")
      # Kept out of the HTML parser's way inside the script element.
      data = JSON.generate(bars).gsub('</', '<\/')
      height = (bars.size * 34) + 40
      <<~HTML
        <h2 class="sr-only">#{title}</h2>
        <div style="position: relative; width: 100%; height: #{height}px;">
          <canvas id="benchmark" role="img" aria-label="#{title}">#{title}</canvas>
        </div>
        <script src="https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.js"></script>
        <script>
        (function () {
          const rows = #{data};
          const repeated = #{repeated};
          const root = document.documentElement;
          const css = getComputedStyle(root);
          const dark = root.dataset.mode ? root.dataset.mode === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches;
          const muted = css.getPropertyValue('--text-muted').trim() || '#898781';
          const ink = css.getPropertyValue('--text-secondary').trim() || '#52514e';
          const time = s => s >= 1 ? s.toFixed(2) + ' s' : s >= 0.001 ? (s * 1000).toFixed(1) + ' ms' : (s * 1000).toFixed(3) + ' ms';
          const longest = Math.max(...rows.map(r => r.max));
          const seconds = longest >= 1;
          // As many decimals as the step between ticks needs.
          const tick = (v, i, ticks) => {
            const unit = seconds ? 1 : 1000;
            const step = ticks.length > 1 ? Math.abs(ticks[1].value - ticks[0].value) * unit : 1;
            const decimals = Math.max(0, -Math.floor(Math.log10(step)));
            return (v * unit).toFixed(decimals) + (seconds ? ' s' : ' ms');
          };
          // The range from the shortest to the longest time, and the time of
          // each test at the end of its bar. With a range, the time is above
          // the range's line, so that it isn't read as the longest time.
          const marks = {
            id: 'marks',
            afterDatasetsDraw(chart) {
              const ctx = chart.ctx;
              const x = chart.scales.x;
              ctx.save();
              ctx.strokeStyle = ink;
              ctx.fillStyle = ink;
              ctx.lineWidth = 1.5;
              ctx.font = '12px ' + Chart.defaults.font.family;
              ctx.textBaseline = repeated ? 'bottom' : 'middle';
              chart.getDatasetMeta(0).data.forEach((bar, i) => {
                const r = rows[i];
                if (repeated) {
                  const from = x.getPixelForValue(r.min);
                  const to = x.getPixelForValue(r.max);
                  ctx.beginPath();
                  ctx.moveTo(from, bar.y); ctx.lineTo(to, bar.y);
                  ctx.moveTo(from, bar.y - 5); ctx.lineTo(from, bar.y + 5);
                  ctx.moveTo(to, bar.y - 5); ctx.lineTo(to, bar.y + 5);
                  ctx.stroke();
                }
                ctx.fillText(time(r.median), bar.x + 6, repeated ? bar.y - 6 : bar.y);
              });
              ctx.restore();
            }
          };
          new Chart(document.getElementById('benchmark'), {
            type: 'bar',
            plugins: [marks],
            data: {
              labels: rows.map(r => r.label),
              datasets: [{ data: rows.map(r => r.median), backgroundColor: '#{BAR_COLOR}', borderRadius: { topRight: 4, bottomRight: 4 }, borderSkipped: false, barThickness: 20 }]
            },
            options: {
              indexAxis: 'y', responsive: true, maintainAspectRatio: false,
              layout: { padding: { right: 70 } },
              plugins: {
                legend: { display: false },
                tooltip: {
                  callbacks: {
                    label: item => {
                      const r = rows[item.dataIndex];
                      return repeated
                        ? ['Median: ' + time(r.median), 'Shortest: ' + time(r.min), 'Longest: ' + time(r.max)]
                        : time(r.median);
                    }
                  }
                }
              },
              scales: {
                // Room for the longest time, which can be past every median.
                x: { min: 0, suggestedMax: longest, ticks: { color: muted, callback: tick, maxRotation: 0 }, grid: { color: dark ? '#2c2c2a' : '#e1e0d9' } },
                y: { ticks: { color: ink, font: { size: 12 }, autoSkip: false, crossAlign: 'far' }, grid: { display: false } }
              }
            }
          });
        })();
        </script>
      HTML
    end

  end
end
