# The chart of a benchmark that run_benchmark returns, as HTML, for the agent
# to show in the conversation as it is. Every chart is made the same way,
# instead of each agent designing its own.
#
# It shows a bar for the time of each test, with the time written next to it.
# When the tests ran several times, the bar is the median, and a line across
# it spans the shortest to the longest time.
#
# When every test is marked with SpeedUp's `compare`, it shows the tests of a
# group side by side instead, with a color for each variant.

require 'cgi'
require 'json'

module SketchUpBridge
  module BenchmarkChart

    BAR_COLOR = '#2a78d6'.freeze

    # The categorical colors for variants, in light and dark mode, in the
    # order they are given out. More variants than colors get the flat chart.
    VARIANT_COLORS = [
      ['#2a78d6', '#3987e5'], ['#eb6834', '#d95926'], ['#1baf7a', '#199e70'], ['#eda100', '#c98500'],
      ['#e87ba4', '#d55181'], ['#008300', '#0ca30c'], ['#6250d6', '#9085e9'], ['#e34948', '#e66767']
    ].freeze

    # @param [Hash] report the SpeedUp runner's report of a benchmark
    # @return [String, nil] nil when no test has a time to chart
    def self.html(report)
      benchmarks = report['benchmarks'].reject { |benchmark| benchmark['error'] }
      prefixes = class_prefixes(benchmarks.map { |benchmark| benchmark['name'] })
      tests = benchmarks.zip(prefixes).flat_map do |benchmark, prefix|
        benchmark['tests'].map { |test| [prefix, test] }
      end
      return nil if tests.empty?

      names = benchmarks.map { |benchmark| benchmark['name'] }.join(', ')
      repeated = report['repeat'] > 1
      grouped = groups(tests)
      return grouped_page(names, grouped, repeated) if grouped

      page(names, tests.map { |prefix, test| bar(prefix, test) }, repeated)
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
      label = prefix + test['test'].sub(/\Aprofile_/, '')
      times(test['seconds']).merge(label: label)
    end

    def self.times(seconds)
      { median: median(seconds), min: seconds.min, max: seconds.max }
    end

    # The groups and the variants, in the order the tests ran, with the times
    # of each variant in each group, or nil where a group lacks a variant.
    #
    # @param [Array<Array(String, Hash)>] tests the class prefix and the test
    # @return [Hash, nil] nil unless every test is marked with a group and a
    #   variant, and there are colors for all the variants
    def self.groups(tests)
      return nil unless tests.all? { |_prefix, test| test['group'] && test['variant'] }

      keyed = tests.map do |prefix, test|
        group = prefix.empty? ? test['group'].to_s : "#{prefix.chomp('#')} #{test['group']}"
        [group, test['variant'].to_s, test]
      end
      variants = keyed.map { |_group, variant, _test| variant }.uniq
      return nil if variants.size > VARIANT_COLORS.size

      labels = keyed.map(&:first).uniq
      series = variants.zip(VARIANT_COLORS).map do |variant, (light, dark)|
        found = labels.map do |label|
          match = keyed.find { |group, name, _test| group == label && name == variant }
          match && times(match[2]['seconds'])
        end
        { name: variant, light: light, dark: dark, times: found }
      end
      { groups: labels, variants: series }
    end

    # Kept out of the HTML parser's way inside the script element.
    def self.script_data(data)
      JSON.generate(data).gsub('</', '<\/')
    end

    # What both charts share: the colors of the conversation, and how times
    # and ticks are written.
    #
    # @param [Numeric] longest the longest time on the chart, in seconds
    def self.common_script(longest, repeated)
      <<~JS
        const repeated = #{repeated};
        const root = document.documentElement;
        const css = getComputedStyle(root);
        const dark = root.dataset.mode ? root.dataset.mode === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches;
        const muted = css.getPropertyValue('--text-muted').trim() || '#898781';
        const ink = css.getPropertyValue('--text-secondary').trim() || '#52514e';
        const time = s => s >= 1 ? s.toFixed(2) + ' s' : s >= 0.001 ? (s * 1000).toFixed(1) + ' ms' : (s * 1000).toFixed(3) + ' ms';
        const longest = #{longest};
        const seconds = longest >= 1;
        // As many decimals as the step between ticks needs.
        const tick = (v, i, ticks) => {
          const unit = seconds ? 1 : 1000;
          const step = ticks.length > 1 ? Math.abs(ticks[1].value - ticks[0].value) * unit : 1;
          const decimals = Math.max(0, -Math.floor(Math.log10(step)));
          return (v * unit).toFixed(decimals) + (seconds ? ' s' : ' ms');
        };
        const grid = dark ? '#2c2c2a' : '#e1e0d9';
      JS
    end

    def self.page(names, bars, repeated)
      title = CGI.escapeHTML("Benchmark of #{names}#{repeated ? ', median time of each test' : ''}")
      height = (bars.size * 34) + 40
      <<~HTML
        <h2 class="sr-only">#{title}</h2>
        <div style="position: relative; width: 100%; height: #{height}px;">
          <canvas id="benchmark" role="img" aria-label="#{title}">#{title}</canvas>
        </div>
        <script src="https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.js"></script>
        <script>
        (function () {
          const rows = #{script_data(bars)};
          #{common_script(bars.map { |bar| bar[:max] }.max, repeated).gsub("\n", "\n  ").rstrip}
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
                x: { min: 0, suggestedMax: longest, ticks: { color: muted, callback: tick, maxRotation: 0 }, grid: { color: grid } },
                y: { ticks: { color: ink, font: { size: 12 }, autoSkip: false, crossAlign: 'far' }, grid: { display: false } }
              }
            }
          });
        })();
        </script>
      HTML
    end

    def self.grouped_page(names, groups, repeated)
      title = CGI.escapeHTML("Benchmark of #{names}, by group#{repeated ? ', median time of each test' : ''}")
      longest = groups[:variants].flat_map { |variant| variant[:times].compact.map { |times| times[:max] } }.max
      <<~HTML
        <h2 class="sr-only">#{title}</h2>
        <div id="benchmarkLegend" style="display: flex; flex-wrap: wrap; gap: 16px; margin-bottom: 8px; font-size: 12px; color: var(--text-secondary);"></div>
        <div style="position: relative; width: 100%; height: 320px;">
          <canvas id="benchmark" role="img" aria-label="#{title}">#{title}</canvas>
        </div>
        <script src="https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.js"></script>
        <script>
        (function () {
          const data = #{script_data(groups)};
          #{common_script(longest, repeated).gsub("\n", "\n  ").rstrip}
          const color = v => dark ? v.dark : v.light;
          const legend = document.getElementById('benchmarkLegend');
          data.variants.forEach(v => {
            const item = document.createElement('span');
            item.style.cssText = 'display: flex; align-items: center; gap: 4px;';
            const swatch = document.createElement('span');
            swatch.style.cssText = 'width: 10px; height: 10px; border-radius: 2px; background: ' + color(v) + ';';
            item.append(swatch, v.name);
            legend.append(item);
          });
          // The range from the shortest to the longest time of each test.
          const ranges = {
            id: 'ranges',
            afterDatasetsDraw(chart) {
              if (!repeated) return;
              const ctx = chart.ctx;
              const y = chart.scales.y;
              ctx.save();
              ctx.strokeStyle = ink;
              ctx.lineWidth = 1.5;
              data.variants.forEach((v, d) => {
                chart.getDatasetMeta(d).data.forEach((bar, g) => {
                  const t = v.times[g];
                  if (!t) return;
                  const from = y.getPixelForValue(t.min);
                  const to = y.getPixelForValue(t.max);
                  ctx.beginPath();
                  ctx.moveTo(bar.x, from); ctx.lineTo(bar.x, to);
                  ctx.moveTo(bar.x - 4, from); ctx.lineTo(bar.x + 4, from);
                  ctx.moveTo(bar.x - 4, to); ctx.lineTo(bar.x + 4, to);
                  ctx.stroke();
                });
              });
              ctx.restore();
            }
          };
          new Chart(document.getElementById('benchmark'), {
            type: 'bar',
            plugins: [ranges],
            data: {
              labels: data.groups,
              datasets: data.variants.map(v => ({
                label: v.name, data: v.times.map(t => t ? t.median : null), backgroundColor: color(v),
                borderRadius: { topLeft: 4, topRight: 4 }, borderSkipped: false, maxBarThickness: 18, categoryPercentage: 0.75, barPercentage: 0.9
              }))
            },
            options: {
              responsive: true, maintainAspectRatio: false,
              interaction: { mode: 'index', intersect: false },
              plugins: {
                legend: { display: false },
                tooltip: {
                  filter: item => data.variants[item.datasetIndex].times[item.dataIndex] !== null,
                  callbacks: {
                    title: items => items.length ? data.groups[items[0].dataIndex] : '',
                    label: item => {
                      const t = data.variants[item.datasetIndex].times[item.dataIndex];
                      const range = repeated ? ' (' + time(t.min) + ' to ' + time(t.max) + ')' : '';
                      return item.dataset.label + ': ' + time(t.median) + range;
                    }
                  }
                }
              },
              scales: {
                x: { ticks: { color: ink, font: { size: 12 }, autoSkip: false }, grid: { display: false } },
                // Room for the longest time, which can be past every median.
                y: { min: 0, suggestedMax: longest, ticks: { color: muted, callback: tick }, grid: { color: grid } }
              }
            }
          });
        })();
        </script>
      HTML
    end

  end
end
