# frozen_string_literal: true

# Included in all system specs (via rails_helper) to provide screenshot_marker.
#
# Usage:
#   it "opens the composer" do
#     # ... set up state ...
#     screenshot_marker(label: "composer-open")
#     # ... assertions ...
#   end
#
# screenshot_marker is a no-op unless TAKE_SCREENSHOTS=1 is set.
# Output lands in tmp/theme-screenshots/raw/ (or SCREENSHOTS_DIR/raw/).
#
# When run via the theme_screenshots_spec matrix runner, SCREENSHOTS_THEME_ID,
# SCREENSHOTS_THEME_NAME, SCREENSHOTS_MODE, and SCREENSHOTS_DEVICE are injected
# internally as env vars. The before hook sets SiteSetting.default_theme_id so
# every subsequent page visit in the example renders with the correct theme.
#
module ThemeScreenshotMarker
  # After today, so records that fab! makes once per group at the real time come before
  # "now" (a clock in the past puts them in the future, and "new topic" counts break).
  SCREENSHOTS_TIME = Time.utc(2030, 1, 15, 15, 0, 0)
  BASE58_ALPHABET = [*"1".."9", *"A".."H", *"J".."N", *"P".."Z", *"a".."k", *"m".."z"].freeze

  def self.included(base)
    base.before do
      next unless ENV["TAKE_SCREENSHOTS"] == "1"

      SiteSetting.global_notice = ""

      # Same fake data on every run: reseed per example, from its id.
      seed = Zlib.crc32(RSpec.current_example.id)
      Kernel.srand(seed)
      Faker::Config.random = Random.new(seed)

      # Seeded tokens too (invite links), from their own sequence.
      token_rng = Random.new(seed)
      allow(SecureRandom).to receive(:base58).and_wrap_original do |_original, n = 16|
        Array.new(n) { BASE58_ALPHABET[token_rng.rand(BASE58_ALPHABET.size)] }.join
      end

      # One fixed time of day, so timestamps match between runs. The browser's clock
      # starts 10 minutes later, so "posted 10m ago" reads the same on every run.
      # The clock starts at that time and keeps running: a frozen clock breaks examples
      # that need time to pass (edits within the grace period merge into one revision).
      # rspec-mocks, not the Mocha-based freeze_time: the matrix runner nests examples.
      offset = SCREENSHOTS_TIME - Time.now
      allow(Time).to receive(:now).and_wrap_original { |original, *args, **kw| original.call(*args, **kw) + offset }
      allow(Date).to receive(:today) { Time.now.to_date }
      allow(DateTime).to receive(:now) { Time.now.to_datetime }

      if (theme_id = ENV["SCREENSHOTS_THEME_ID"].presence&.to_i) && theme_id != 0
        SiteSetting.default_theme_id = theme_id
      end

      page.driver.with_playwright_page do |pw_page|
        # Discourse skips its own animations (modal sheets, menus) with reduced motion.
        media = { reducedMotion: "reduce" }
        media[:colorScheme] = ENV["SCREENSHOTS_MODE"] if ENV["SCREENSHOTS_MODE"].present?
        pw_page.emulate_media(**media)
        pw_page.clock.install(time: (SCREENSHOTS_TIME + 10.minutes).iso8601)
        # The same Math.random sequence on every page load (theme previews, placeholders).
        pw_page.add_init_script(script: <<~JS)
          (() => {
            let s = #{seed};
            Math.random = () => {
              s = (s + 0x6d2b79f5) | 0;
              let t = Math.imul(s ^ (s >>> 15), 1 | s);
              t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
              return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
            };
          })();
        JS
      end

      page.driver.with_playwright_page do |pw_page|
        pw_page.add_style_tag(content: "#global-notice-theme-preview { display: none !important; }")
      end
    end
  end

  # `only:` constrains which device leg of the matrix the screenshot belongs
  # to. Use it for features that don't exist on the other device (e.g. the
  # full search menu is desktop-only). The orchestrator parses this kwarg
  # from the source to also skip the surrounding example on the wrong leg —
  # this in-method check is a belt-and-braces fallback.
  def screenshot_marker(label:, only: nil)
    return unless ENV["TAKE_SCREENSHOTS"] == "1"

    device = ENV["SCREENSHOTS_DEVICE"] || "desktop"

    return if only && only.to_s != device

    output_dir = ENV["SCREENSHOTS_DIR"] || Rails.root.join("tmp/theme-screenshots").to_s
    raw_dir = File.join(output_dir, "raw")
    FileUtils.mkdir_p(raw_dir)
    theme_name = ENV["SCREENSHOTS_THEME_NAME"] || "default"
    mode = ENV["SCREENSHOTS_MODE"] || "light"

    page.driver.with_playwright_page do |pw_page|
      unless @message_bus_blocked
        pw_page.route(%r{/message-bus/}, ->(route, _request) { route.abort })
        @message_bus_blocked = true
      end
      pw_page.wait_for_load_state(state: "networkidle", timeout: 10_000)
    rescue Playwright::TimeoutError
      # page is visually complete; a stray background request is still open
    end

    # Wait for the page to stop changing (a list that renders late, a sidebar
    # section that loads after the page), then for its fonts.
    page.driver.with_playwright_page do |pw_page|
      pw_page.evaluate(<<~JS)
        () => new Promise((resolve) => {
          let quiet;
          const done = () => { observer.disconnect(); resolve(); };
          const observer = new MutationObserver(() => {
            clearTimeout(quiet);
            quiet = setTimeout(done, 500);
          });
          observer.observe(document.body, { subtree: true, childList: true, attributes: true, characterData: true });
          quiet = setTimeout(done, 500);
          setTimeout(done, 5000);
        }).then(() => document.fonts.ready).then(() => true)
      JS
    end

    filename = File.join(raw_dir, "#{device}-#{theme_name}-#{mode}-#{label}.png")

    page.driver.with_playwright_page do |pw_page|
      pw_page.set_viewport_size(width: pw_page.viewport_size[:width], height: 1200)
      pw_page.screenshot(path: filename, animations: "disabled", caret: "hide")
    end

    puts "📸 #{filename}"
  end
end
