# frozen_string_literal: true

require "optparse"
require "fileutils"
require "zlib"
require "kochab"
require "zaniah"
require "zaniah/ui"
require_relative "auva/version"
require_relative "auva/color_space"
require_relative "auva/token_resolver"

module Auva
  class Error < StandardError
    attr_reader :path, :line

    def initialize(message, path: nil, line: nil)
      @path = path
      @line = line
      suffix = [line && "line #{line}", path && path.join(".")].compact.join(": ")
      super(suffix.empty? ? message : "#{message} (#{suffix})")
    end
  end

  PAIRS = [
    %w[text background], %w[text_muted background], %w[text surface],
    %w[accent_text accent], %w[text_inverse accent], %w[text surface_hover]
  ].freeze
  AA = 4.5
  # suggestion is a hex color that passes AA in place of the first of a pair that fails.
  Contrast = Data.define(:pair, :ratio, :aa, :aaa, :suggestion) do
    def initialize(suggestion: nil, **values) = super
  end

  module_function

  def load(path)
    source = File.read(path, encoding: "UTF-8")
    document = Kochab.parse(source)
    raise Kochab::ParseError.new(document.errors) unless document.valid?
    tokens = document.value
    raise Error, "top-level tokens must be an object" unless tokens.is_a?(Hash)

    ThemeBuilder.new(tokens, document).call
  rescue Errno::ENOENT
    raise Error, "token file not found: #{path}"
  rescue Kochab::ParseError => error
    first = error.errors.find { |entry| entry.severity == :error }
    line = first && source&.byteslice(0...first.range.begin).to_s.count("\n") + 1
    raise Error.new(error.message, line: line)
  end

  def builtin(name)
    case name.to_s
    when "dark" then Zaniah::Theme.dark
    when "light" then Zaniah::Theme.light
    when "high_contrast", "high-contrast" then Zaniah::Theme.high_contrast
    when "none" then Zaniah::Theme.dark
    else raise Error, "unknown built-in theme: #{name}"
    end
  end

  def contrast(theme, pairs: PAIRS)
    pairs.map do |foreground, background|
      bg = composite(theme.colors.public_send(background), theme.colors.background)
      fg = composite(theme.colors.public_send(foreground), bg)
      ratio = fg.contrast_ratio(bg)
      Contrast.new(pair: "#{foreground} / #{background}", ratio: ratio,
        aa: ratio >= AA, aaa: ratio >= 7.0, suggestion: (readable(fg, bg) if ratio < AA))
    end
  end

  # The nearest mix of the color with black or white that passes AA. Mixing in OKLab keeps the hue.
  def readable(color, background)
    lab = ColorSpace.srgb_to_oklab([color.r, color.g, color.b])
    (1..200).each do |step|
      [[0.0, lab[0]], [1.0, 1 - lab[0]]].each do |target, distance|
        share = distance.zero? ? 1.0 : [step * 0.005 / distance, 1.0].min
        mixed = lab.zip([target, 0.0, 0.0]).map { |from, to| from + (to - from) * share }
        hex = "#" + ColorSpace.to_srgb("oklab", mixed).map { |channel| format("%02x", (channel * 255).round) }.join
        return hex if Zaniah::Color.parse(hex).contrast_ratio(background) >= AA
      end
    end
    nil
  end
  private_class_method :readable

  def composite(color, backdrop) = color.a >= 1 ? color : backdrop.mix(color, color.a).with_alpha(1)
  private_class_method :composite

  class ThemeBuilder
    EASINGS = %i[linear ease_in ease_out ease_in_out].freeze

    def initialize(tokens, document)
      @document = document
      @tokens = TokenResolver.new(tokens) { |message, path| raise_token(message, path) }.call
      validate_top_level
      @base = Auva.builtin(tokens["extends"] || "dark")
    end

    def call
      overrides = {
        colors: build_colors,
        typography: build_data(:typography),
        motion: build_data(:motion),
        spacing: build_hash(:spacing, integer_keys: true),
        radii: build_hash(:radii, symbol_keys: true),
        shadows: build_shadows
      }
      overrides[:syntax] = build_syntax if @tokens.key?("syntax")
      @base.with(**overrides)
    end

    private

    def validate_top_level
      unknown = @tokens.keys.map(&:to_s) - %w[extends colors typography spacing radii shadows motion syntax]
      raise_token("unknown token category: #{unknown.join(", ")}", [unknown.first]) unless unknown.empty?
      base = @tokens["extends"]
      unless base.nil? || %w[dark light high_contrast high-contrast none].include?(base)
        raise_token("extends must be dark, light, high_contrast, or none", ["extends"])
      end
    end

    def build_colors
      values = @tokens.fetch("colors", {})
      ensure_hash(values, ["colors"])
      validate_keys(values, @base.colors.members.map(&:to_s), ["colors"])
      overrides = values.to_h { |key, value| [key.to_sym, parse_color(value, ["colors", key])] }
      @base.colors.with(**overrides)
    end

    def build_syntax
      raise_token("syntax tokens require a Zaniah theme with syntax support", ["syntax"]) unless @base.respond_to?(:syntax)
      values = @tokens.fetch("syntax", {})
      ensure_hash(values, ["syntax"])
      validate_keys(values, @base.syntax.members.map(&:to_s), ["syntax"])
      overrides = values.to_h { |key, value| [key.to_sym, parse_color(value, ["syntax", key])] }
      @base.syntax.with(**overrides)
    end

    def build_data(category)
      values = @tokens.fetch(category.to_s, {})
      ensure_hash(values, [category.to_s])
      validate_keys(values, @base.public_send(category).members.map(&:to_s), [category.to_s])
      converted = values.to_h do |key, value|
        path = [category.to_s, key]
        converted_value = convert_scalar(value, path)
        validate_scalar(converted_value, @base.public_send(category).public_send(key.to_sym), path)
        [key.to_sym, converted_value]
      end
      @base.public_send(category).with(**converted)
    end

    def build_hash(category, integer_keys: false, symbol_keys: false)
      values = @tokens.fetch(category.to_s, {})
      ensure_hash(values, [category.to_s])
      base = @base.public_send(category)
      validate_keys(values, base.keys.map(&:to_s), [category.to_s]) if symbol_keys
      values.each_with_object(base.dup) do |(key, value), result|
        normalized = integer_keys ? Integer(key, 10) : (symbol_keys ? key.to_sym : key)
        result[normalized] = numeric(value, [category.to_s, key])
      rescue ArgumentError
        raise_token("#{category} key must be numeric", [category.to_s, key])
      end.freeze
    end

    def build_shadows
      values = @tokens.fetch("shadows", {})
      ensure_hash(values, ["shadows"])
      validate_keys(values, @base.shadows.keys.map(&:to_s), ["shadows"])
      values.each_with_object(@base.shadows.dup) do |(key, value), result|
        ensure_hash(value, ["shadows", key])
        known = Zaniah::Shadow.members.map(&:to_s)
        validate_keys(value, known, ["shadows", key])
        converted = value.transform_keys(&:to_sym)
        converted[:color] = parse_color(converted[:color], ["shadows", key, "color"]) if converted.key?(:color)
        %i[x y blur spread].each do |name|
          next unless converted.key?(name)
          numeric(converted[name], ["shadows", key, name.to_s])
          raise_token("expected a nonnegative number", ["shadows", key, name.to_s]) if %i[blur spread].include?(name) && converted[name].negative?
        end
        raise_token("expected a boolean", ["shadows", key, "inset"]) unless !converted.key?(:inset) || converted[:inset] == true || converted[:inset] == false
        result[key.to_sym] = @base.shadows.fetch(key.to_sym).with(**converted)
      end.freeze
    end

    def validate_keys(values, known, path)
      unknown = values.keys.map(&:to_s) - known
      raise_token("unknown token: #{unknown.join(", ")}", path + [unknown.first]) unless unknown.empty?
    end

    def ensure_hash(value, path)
      raise_token("expected an object", path) unless value.is_a?(Hash)
    end

    def convert_scalar(value, path)
      value.is_a?(String) && path.first == "motion" && path.last.to_s.start_with?("easing_") ? value.to_sym : value
    end

    def validate_scalar(value, base, path)
      valid = case base
      when Numeric then value.is_a?(Numeric) && value.finite? && (path.first != "typography" || value.positive?)
      when Symbol then EASINGS.include?(value)
      when String then value.is_a?(String)
      when TrueClass, FalseClass then value == true || value == false
      else true
      end
      raise_token("invalid value", path) unless valid
    end

    def numeric(value, path)
      raise_token("expected a finite number", path) unless value.is_a?(Numeric) && value.finite?
      value
    end

    def parse_color(value, path)
      Zaniah::Color.parse(value)
    rescue ArgumentError, TypeError
      raise_token("invalid color", path)
    end

    def raise_token(message, path)
      range = @document.range_of(path.compact)
      line = range && @document.text.byteslice(0...range.begin).count("\n") + 1
      raise Error.new(message, path: path.compact, line: line)
    end
  end

  class Png
    def self.write(theme, path, width: 800, height: 480, category: :colors)
      File.binwrite(path, bytes(theme, width: width, height: height, category: category))
    end

    def self.bytes(theme, width: 800, height: 480, category: :colors)
      preview_theme = theme.with(motion: theme.motion.with(reduced: true))
      app = Zaniah::App.new
      window = app.open_window(backend: :headless, width: width, height: height)
      app.global(:theme, preview_theme)
      window.text_system = text_system
      window.draw { Preview.element(preview_theme, category: category) }
      window.tick
      Zaniah::PNG.encode(window.device.width.to_i, window.device.height.to_i, window.device.pixels)
    ensure
      window&.close
    end

    def self.write_sheets(theme, directory, categories: Preview::CATEGORIES)
      FileUtils.mkdir_p(directory)
      categories.each do |category|
        write(theme, File.join(directory, "#{category}.png"), category: category)
      end
    end

    # The bundled font keeps Latin text identical across machines; installed fonts
    # only supply the characters it lacks.
    def self.text_system
      bundled = Zaniah::TextSystem::FontDB.new(paths: []).find
      Zaniah::TextSystem::Renderer.new(font: bundled, font_db: Zaniah::TextSystem::FontDB.new)
    end

    def self.encode(width, height, pixels)
      raw = (0...height).map { |y| "\0".b + pixels.slice(y * width, width).join }.join
      "\x89PNG\r\n\x1a\n".b + png_chunk("IHDR", [width, height, 8, 6, 0, 0, 0].pack("NNCCCCC")) +
        png_chunk("IDAT", Zlib::Deflate.deflate(raw)) + png_chunk("IEND", "")
    end

    def self.rgba(color)
      color.to_a.map { |channel| (channel.clamp(0, 1) * 255).round }.pack("C4")
    end
    private_class_method :rgba

    def self.png_chunk(type, payload)
      [payload.bytesize, type, payload, Zlib.crc32(type + payload)].pack("N a4 a* N")
    end
    private_class_method :png_chunk
  end

  class Preview
    CATEGORIES = %i[colors typography spacing radii shadows motion buttons components].freeze
    COMPONENT_COUNT = 31
    GalleryItem = Data.define(:name, :component) do
      def label = name
    end

    def self.render(theme, category: :colors, width: 800, height: 480)
      raise Error, "unknown preview category: #{category}" unless CATEGORIES.include?(category.to_sym)
      Png.bytes(theme, width: width, height: height, category: category)
    end

    def self.render_all(theme, directory)
      Png.write_sheets(theme, directory)
    end

    def self.element(theme, category: :colors)
      category = category.to_sym
      raise Error, "unknown preview category: #{category}" unless CATEGORIES.include?(category)
      return component_gallery(theme) if category == :components
      return typography_preview(theme) if category == :typography
      return token_preview(theme, category) unless category == :colors
      title = Zaniah::Text.new("Auva · #{category}", size: 26, color: theme.colors.text)
      swatches = theme.colors.members.map { |name| color_swatch(name, theme.colors.public_send(name), theme) }
      rows = swatches.each_slice(4).map { |row| Zaniah::Div.new.flex_row.gap(16).children(row) }
      Zaniah::Div.new.flex_col.p(32).gap(20).bg(theme.colors.background).child(title).children(rows)
    end

    def self.color_swatch(name, color, theme)
      sample = Zaniah::Div.new.w(44).h(44).rounded(6).bg(color).border(1).border_color(theme.colors.border)
      Zaniah::Div.new.w(172).flex_row.gap(10).items_center.child(sample).child(
        Zaniah::Div.new.flex_col.child(Zaniah::Text.new(name.to_s, size: 13, color: theme.colors.text))
          .child(Zaniah::Text.new(hex(color), size: 12, color: theme.colors.text_muted))
      )
    end

    def self.hex(color)
      channels = color.to_a.map { |channel| (channel.clamp(0, 1) * 255).round }
      channels.pop if channels.last == 255
      channels.map { |channel| format("%02x", channel) }.join.prepend("#")
    end
    private_class_method :color_swatch, :hex

    def self.typography_preview(theme)
      sizes = %i[xs sm md lg xl] + ["2xl"]
      body = Zaniah::Div.new.flex_col.gap(12).children(sizes.map do |size|
        Zaniah::UI::Card.new(
          Zaniah::UI::Label.new(size.to_s, tone: :muted, size: :xs),
          size == "2xl" ? Zaniah::Text.new("Aa あいう漢字 — #{size}", size: theme.typography.size_2xl, color: theme.colors.text) :
            Zaniah::UI::Label.new("Aa あいう漢字 — #{size}", size: size, wrap: :word)
        )
      end)
      Zaniah::Div.new.flex_col.p(32).gap(12).bg(theme.colors.background)
        .child(Zaniah::UI::Label.new("Auva · typography", size: :xl)).child(Zaniah::ScrollView.new(scrollbar: :always).flex_1.child(body))
    end

    def self.token_preview(theme, category)
      title = Zaniah::UI::Label.new("Auva · #{category}", size: :xl)
      body = case category
      when :spacing
        theme.spacing.sort_by { |key, _value| key }.first(8).map do |key, value|
          Zaniah::Div.new.flex_row.items_center.gap(12).child(
            Zaniah::UI::Label.new("spacing[#{key}] = #{value}", size: :sm)
          ).child(Zaniah::Div.new.w([value, 240].min).h(24).bg(theme.colors.accent))
        end
      when :radii
        theme.radii.map do |name, radius|
          Zaniah::Div.new.flex_row.items_center.gap(12).child(
            Zaniah::UI::Label.new("radii.#{name} = #{radius}", size: :sm)
          ).child(Zaniah::Div.new.w(180).h(56).bg(theme.colors.surface).border(1)
            .border_color(theme.colors.border).rounded(radius))
        end
      when :shadows
        theme.shadows.map do |name, shadow|
          Zaniah::Div.new.flex_row.items_center.gap(12).child(
            Zaniah::UI::Label.new("shadows.#{name}", size: :sm)
          ).child(Zaniah::Div.new.w(180).h(56).bg(theme.colors.surface).rounded(theme.radii[:md])
            .style(shadows: shadow))
        end
      when :motion
        %i[duration_fast duration_base duration_slow easing_standard easing_decelerate easing_accelerate reduced].map do |name|
          value = theme.motion.public_send(name)
          Zaniah::UI::Card.new(Zaniah::UI::Label.new(name.to_s, tone: :muted, size: :xs),
            Zaniah::UI::Label.new(value.to_s, size: :md))
        end
      when :buttons
        disabled = Zaniah::UI::Button.new("Disabled").disabled
        [Zaniah::UI::Button.new("Primary"), Zaniah::UI::Button.new("Secondary", variant: :secondary),
          Zaniah::UI::Button.new("Danger", variant: :danger), disabled]
      else
        []
      end
      body = Zaniah::Div.new.flex_col.gap(12).children(body)
      Zaniah::Div.new.flex_col.p(32).gap(16).bg(theme.colors.background).child(title).child(
        Zaniah::ScrollView.new(scrollbar: :always).flex_1.child(body)
      )
    end

    def self.component_gallery(theme)
      rows = [
        ["Button", Zaniah::UI::Button.new("Primary")],
        ["IconButton", Zaniah::UI::IconButton.new(:info, label: "Info")],
        ["ToggleButton", Zaniah::UI::ToggleButton.new("Toggle", value: true)],
        ["ButtonGroup", Zaniah::UI::ButtonGroup.new(Zaniah::UI::Button.new("One"), Zaniah::UI::Button.new("Two", variant: :secondary))],
        ["Checkbox", Zaniah::UI::Checkbox.new("Accept", value: true)],
        ["Radio", Zaniah::UI::Radio.new("Choice", value: true)],
        ["RadioGroup", Zaniah::UI::RadioGroup.new([["Dark", :dark], ["Light", :light]], value: :dark)],
        ["Switch", Zaniah::UI::Switch.new("Enabled", value: true)],
        ["Slider", Zaniah::UI::Slider.new(value: 65, label: "Volume")],
        ["RangeSlider", Zaniah::UI::RangeSlider.new(value: [20, 80])],
        ["ProgressBar", Zaniah::UI::ProgressBar.new(value: 72)],
        ["Spinner", Zaniah::UI::Spinner.new],
        ["Badge", Zaniah::UI::Badge.new("New", variant: :success)],
        ["Card", Zaniah::UI::Card.new(Zaniah::UI::Label.new("Card content"))],
        ["TextField", Zaniah::UI::TextField.new("Example", label: "Name")],
        ["TextArea", Zaniah::UI::TextArea.new("Longer text", rows: 2, label: "Description")],
        ["Select", Zaniah::UI::Select.new([["Dark", :dark], ["Light", :light]], value: :dark)],
        ["MultiSelect", Zaniah::UI::MultiSelect.new(%w[Ruby UI], value: ["Ruby"])],
        ["Tabs", Zaniah::UI::Tabs.new([["Overview", Zaniah::UI::Label.new("Overview")], ["Details", Zaniah::UI::Label.new("Details")]])],
        ["Accordion", Zaniah::UI::Accordion.new([["Details", Zaniah::UI::Label.new("Expanded content")]], open: [0])],
        ["Breadcrumb", Zaniah::UI::Breadcrumb.new(["Home", "Design", "Preview"])],
        ["Pagination", Zaniah::UI::Pagination.new(page: 2, pages: 4)],
        ["Table", Zaniah::UI::Table.new([{name: "Alpha", value: "1"}, {name: "Beta", value: "2"}], columns: [
          {key: :name, label: "Name", width: 160, sortable: false}, {key: :value, label: "Value", width: 100, sortable: false}
        ], height: 110, selection: :none)],
        ["ListView", Zaniah::UI::ListView.new(%w[First Second Third], height: 100)],
        ["TreeView", Zaniah::UI::TreeView.new([{id: :root, label: "Root", children: [{id: :leaf, label: "Leaf"}]}], height: 100)],
        ["EmptyState", Zaniah::UI::EmptyState.new("Nothing here", message: "Add an item to continue")],
        ["Sparkline", Zaniah::UI::Sparkline.new([1, 3, 2, 5])],
        ["BarChart", Zaniah::UI::BarChart.new({"Build" => [2, 4, 3]}, width: 240, height: 100)],
        ["RichText", Zaniah::UI::RichText.new([{text: "Highlighted", color: theme.colors.accent}, " text"])],
        ["Divider", Zaniah::UI::Divider.new],
        ["StatusBar", Zaniah::UI::StatusBar.new(Zaniah::UI::Label.new("Ready"), Zaniah::UI::Badge.new("OK", variant: :success))]
      ]
      items = rows.map { |name, component| GalleryItem.new(name, component) }
      body = Zaniah::UI::ListView.new(items, height: 560, row_height: 180) do |item, _index|
        Zaniah::UI::Card.new(Zaniah::UI::Label.new(item.name, tone: :muted, size: :xs), item.component)
      end
      Zaniah::Div.new.flex_col.p(32).gap(12).bg(theme.colors.background)
        .child(Zaniah::UI::Label.new("Auva · components (#{rows.length})", size: :xl))
        .child(Zaniah::ScrollView.new(scrollbar: :always).flex_1.child(body))
    end

    def self.show(theme, category: :colors, backend: :auto, watcher: nil, title: "Auva", themes: nil)
      selected = backend == :auto ? (RUBY_PLATFORM.include?("darwin") ? :mac : RUBY_PLATFORM.match?(/mswin|mingw/) ? :windows : :linux) : backend
      app = Zaniah::App.new
      window = app.open_window(backend: selected, width: 800, height: 600, title: title)
      window.text_system = Png.text_system
      current = theme
      app.global(:theme, current)
      tabs = build_theme_tabs(themes, category) do |index|
        current = themes.fetch(index).last
        app.global(:theme, current)
        window.request_frame
      end if themes && themes.length > 1
      window.draw do
        root = tabs ? Zaniah::Div.new.flex_col.bg(current.colors.background).child(tabs) : element(current, category: category)
        root
      end
      window.on_tick do
        if watcher&.poll
          unless watcher.error
            current = watcher.theme
            app.global(:theme, current)
          end
          window.request_frame
        end
      end
      window.run
    ensure
      window&.close
    end

    def self.build_theme_tabs(themes, category, &on_change)
      items = themes.map { |name, preview_theme| [name.to_s, element(preview_theme, category: category)] }
      Zaniah::UI::Tabs.new(items).on_change { |index, _event, _context| on_change&.call(index) }
    end
    private_class_method :build_theme_tabs
  end

  class Watcher
    attr_reader :theme, :error

    def initialize(path, theme: nil, latency: 0.1)
      @path, @theme, @latency, @last = path, theme || Auva.load(path), latency, File.mtime(path)
      @watch = begin
        Zaniah::Platform.watch(File.dirname(File.expand_path(path)), latency: latency)
      rescue StandardError => error
        @error = error
        nil
      end
    end

    def poll
      events = @watch ? @watch.poll(timeout: 0) : []
      changed = events.any? { |event| File.expand_path(event.path) == File.expand_path(@path) }
      changed ||= File.file?(@path) && File.mtime(@path) != @last
      return false unless changed
      @last = File.mtime(@path)
      @theme = Auva.load(@path)
      @error = nil
      true
    rescue StandardError => error
      @error = error
      false
    end
  end

  class CLI
    def self.run(argv, out: $stdout, err: $stderr)
      options = {check: false, strict: false, export: nil, category: nil, builtin: nil, themes: nil, no_watch: false, watch: false}
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: auva [TOKENS.jsonc] [options]"
        opts.on("--builtin NAME", "use dark, light, or high_contrast") { |v| options[:builtin] = v }
        opts.on("--check", "check WCAG contrast") { options[:check] = true }
        opts.on("--strict", "fail when AA is not met") { options[:strict] = true }
        opts.on("--export DIR", "write deterministic PNG sheets") { |v| options[:export] = v }
        opts.on("--category NAME", Preview::CATEGORIES, "preview or export one category: #{Preview::CATEGORIES.join(", ")}") { |v| options[:category] = v }
        opts.on("--themes NAMES", "comma-separated built-in themes") { |v| options[:themes] = v.split(",").map(&:strip) }
        opts.on("--no-watch", "disable file watching") { options[:no_watch] = true }
        opts.on("--watch", "repeat the check and export when the token file changes") { options[:watch] = true }
      end
      parser.parse!(argv)
      names = options[:themes] || [options[:builtin] || "file"]
      source_path = argv.first unless options[:builtin] || options[:themes]
      raise Error, "--themes needs at least one theme name" if names.empty?
      raise Error, "expected a token file, --builtin NAME, or --themes NAMES" if names.include?("file") && argv.empty?
      themes = names.map { |name| name == "file" ? Auva.load(argv.first) : Auva.builtin(name) }
      failures = report(names, themes, options, out)
      if !options[:export] && !options[:check] && !options[:strict] && out.tty? && defined?(Zaniah::Platform)
        watcher = source_path && !options[:no_watch] ? Watcher.new(source_path, theme: themes.first) : nil
        theme_tabs = options[:themes] ? names.zip(themes) : nil
        begin
          Preview.show(themes.first, category: options[:category] || :colors, watcher: watcher, title: "Auva · #{names.first}", themes: theme_tabs)
        rescue StandardError => error
          err.puts "auva: preview unavailable: #{error.message}"
          out.puts "auva: loaded #{themes.length} theme(s)"
        end
        return 0
      end
      watch(source_path, themes.first, names, options, out, err) if options[:watch] && !options[:no_watch] && source_path
      out.puts "auva: loaded #{themes.length} theme(s)" unless options[:check] || options[:strict] || options[:export]
      options[:strict] && failures.positive? ? 1 : 0
    rescue OptionParser::ParseError, SystemCallError, ArgumentError, Zaniah::Error, Error => error
      err.puts "auva: #{error.message}"
      1
    end

    def self.report(names, themes, options, out)
      themes.each_with_index.sum do |theme, index|
        results = Auva.contrast(theme)
        if options[:check] || options[:strict]
          results.each do |result|
            hint = " (try #{result.pair[/\w+/]} #{result.suggestion})" if result.suggestion
            out.puts "#{result.pair}: #{format("%.2f", result.ratio)}:1 #{result.aaa ? "AAA" : result.aa ? "AA" : "FAIL"}#{hint}"
          end
        end
        if options[:export]
          destination = themes.length == 1 ? options[:export] : File.join(options[:export], names[index])
          Png.write_sheets(theme, destination, categories: options[:category] ? [options[:category]] : Preview::CATEGORIES)
        end
        results.count { |result| !result.aa }
      end
    end

    def self.watch(path, theme, names, options, out, err)
      watcher = Watcher.new(path, theme: theme)
      reported = watcher.error&.message
      out.puts "auva: watching #{path}"
      loop do
        sleep 0.1
        if watcher.poll
          reported = nil
          out.puts "auva: updated"
          report(names, [watcher.theme], options, out)
        elsif watcher.error && watcher.error.message != reported
          reported = watcher.error.message
          err.puts "auva: #{reported}"
        end
      end
    rescue Interrupt
      out.puts "auva: stopped"
    end
    private_class_method :report, :watch
  end
end
