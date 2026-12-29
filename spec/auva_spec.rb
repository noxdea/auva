# frozen_string_literal: true

require "tempfile"
require "fileutils"
require "stringio"
require "json"

RSpec.describe Auva do
  let(:tokens) do
    Tempfile.new(["tokens", ".jsonc"]).tap do |file|
      file.write(<<~JSONC)
        {
          // comments are valid JSONC
          "extends": "light",
          "colors": { "accent": "#245b9b" },
          "motion": { "reduced": true }
        }
      JSONC
      file.close
    end
  end

  it "loads JSONC tokens into a theme" do
    theme = Auva.load(tokens.path)
    expect(theme).to be_a(Zaniah::Theme)
    expect(theme.colors.accent).to eq(Zaniah::Color.parse("#245b9b"))
    expect(theme.motion.reduced?).to be(true)
  ensure
    tokens&.unlink
  end

  it "accepts every Zaniah syntax token and inherits unspecified ones" do
    names = %w[keyword string comment number function type constant punctuation operator variable text]
    file = Tempfile.new(["syntax", ".jsonc"])
    file.write(JSON.generate("extends" => "light", "syntax" => names.to_h { |name| [name, "#123456"] }))
    file.close

    theme = Auva.load(file.path)

    expect(theme.syntax.members.map(&:to_s)).to eq(names)
    names.each { |name| expect(theme.syntax.public_send(name)).to eq(Zaniah::Color.parse("#123456")) }
    expect(Auva.builtin("light").syntax.keyword).not_to eq(theme.syntax.keyword)
    File.write(file.path, JSON.generate("extends" => "light", "syntax" => {"keyword" => "#123456"}))
    partial = Auva.load(file.path)
    expect(partial.syntax.string).to eq(Auva.builtin("light").syntax.string)
  ensure
    file&.unlink
  end

  it "reports unknown and invalid syntax colors with their token locations" do
    file = Tempfile.new(["syntax", ".jsonc"])
    file.write("{\n  \"syntax\": { \"keyword\": \"not-a-color\" }\n}\n")
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /invalid color \(line 2: syntax.keyword\)/)
    File.write(file.path, "{\n  \"syntax\": { \"unknown\": \"#fff\" }\n}\n")
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /unknown token.*line 2: syntax.unknown/)
  ensure
    file&.unlink
  end

  def load_tokens(source)
    Tempfile.create(["tokens", ".jsonc"]) do |file|
      file.binmode
      file.write(source)
      file.close
      Auva.load(file.path)
    end
  end

  it "resolves references and W3C design token values" do
    theme = load_tokens(<<~JSONC)
      {
        "$schema": "https://www.designtokens.org/schemas/2025.10/format.json",
        "palette": {
          "$type": "color",
          "blue": { "$value": { "colorSpace": "srgb", "components": [0, "none", 1], "alpha": 0.5 } },
          "wide": { "$value": { "colorSpace": "oklch", "components": [0.6, 0.2, 250], "hex": "#123456" } }
        },
        "gap": { "$value": { "value": 1.25, "unit": "rem" }, "$description": "Page gutter" },
        "plain": { "gray": "#808080" },
        "colors": {
          "$type": "color",
          "accent": { "$value": "{palette.blue}" },
          "border_focus": "{colors.accent}",
          "info": "{palette.wide}",
          "text_muted": "{plain.gray}"
        },
        "typography": {
          "font_sans": { "$type": "fontFamily", "$value": ["Inter", "sans-serif"] },
          "size_md": { "$value": "15px" }
        },
        "spacing": { "4": "{gap}" },
        "shadows": { "md": { "$value": { "color": "{palette.wide}", "offsetX": "0px", "offsetY": { "value": 4, "unit": "px" }, "blur": "12px" } } },
        "motion": {
          "duration_base": { "$value": { "value": 250, "unit": "ms" } },
          "easing_standard": { "$type": "cubicBezier", "$value": [0.42, 0, 1, 1] }
        }
      }
    JSONC
    expect(theme.colors.accent).to eq(Zaniah::Color.new(0.0, 0.0, 1.0, 0.5))
    expect(theme.colors.border_focus).to eq(theme.colors.accent)
    expect(theme.colors.info).to eq(Zaniah::Color.parse("#123456"))
    expect(theme.colors.text_muted).to eq(Zaniah::Color.parse("#808080"))
    expect(theme.typography).to have_attributes(font_sans: "Inter", size_md: 15)
    expect(theme.spacing[4]).to eq(20)
    expect(theme.shadows[:md]).to have_attributes(x: 0, y: 4, blur: 12, color: Zaniah::Color.parse("#123456"))
    expect(theme.motion).to have_attributes(duration_base: 0.25, easing_standard: :ease_in)
  end

  # Greens of the Web Platform Tests for CSS Color 4, and of ITU-R BT.2087 for rec2020.
  it "converts every W3C color space to sRGB" do
    {
      "srgb-linear" => [0, 0.21586, 0], "hsl" => [120, 100, 25.1], "hwb" => [120, 0, 49.8],
      "lab" => [46.2775, -47.5621, 48.5837], "lch" => [46.2775, 67.9892, 134.3912],
      "oklab" => [0.51975, -0.1403, 0.10768], "oklch" => [0.51975, 0.17686, 142.495],
      "display-p3" => [0.21604, 0.49418, 0.13151], "a98-rgb" => [0.281363, 0.498012, 0.116746],
      "prophoto-rgb" => [0.230479, 0.395789, 0.129968], "rec2020" => [0.332322, 0.509792, 0.191779],
      "xyz-d50" => [0.08312, 0.154746, 0.020961], "xyz-d65" => [0.07719, 0.15438, 0.02573]
    }.each do |space, components|
      color = load_tokens(JSON.generate(colors: {text: {"$value" => {colorSpace: space, components: components}}})).colors.text
      expect(color.to_a.map { |channel| (channel * 255).round }).to eq([0, 128, 0, 255]), space
    end
    wide = load_tokens(%({"colors": {"text": {"$value": {"colorSpace": "display-p3", "components": [1, 0, 0]}}}})).colors.text
    expect(wide.to_a).to eq([1.0, 0.0, 0.0, 1.0])
  end

  it "locates references and values that it cannot resolve" do
    chain = (0..150).map { |index| %("c#{index}": {"$value": "{c#{index + 1}}"}) }.join(",")
    {
      %({\n"colors": {"text": "{palette.ink}"}}) => /unknown reference \{palette\.ink\} \(line 2: colors\.text\)/,
      %({"a": {"$value": "{b}"}, "b": {"$value": "{a}"}, "colors": {"text": "{a}"}}) => /circular reference \{a\}/,
      %({#{chain}, "colors": {"text": "{c0}"}}) => /more than 100 nested references/,
      %({"spacing": {"4": "20ms"}}) => /number with the unit px or rem/,
      %({"motion": {"easing_standard": [0.1, 0.2, 0.3, 0.4]}}) => /easing must match/,
      %({"shadows": {"md": [{"y": 1}, {"y": 2}]}}) => /one shadow per token/,
      %({"colors": {"text": {"$value": {"colorSpace": "oklch", "components": [1, 0]}}}}) => /three components/,
      %({"colors": {"text": {"$value": {"colorSpace": "cmyk", "components": [1, 0, 0]}}}}) => /hex fallback/,
      %({"colors": {"text": {"$value": {"colorSpace": "srgb", "components": [1, 0, 0], "alpha": 2}}}}) => /alpha from 0 to 1/,
      %({"colours": {"text": "#fff"}}) => /unknown token category: colours/,
      %({"colors": {"text": {"$value": {"nested": "#fff"}}}}) => /invalid color/
    }.each { |source, message| expect { load_tokens(source) }.to raise_error(Auva::Error, message) }
  end

  it "reports unknown keys with a source line" do
    file = Tempfile.new(["tokens", ".jsonc"])
    file.write("{\n  \"colors\": { \"typo\": \"#fff\" }\n}\n")
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /line 2/)
  ensure
    file&.unlink
  end

  def load_source(source)
    Tempfile.create(["tokens", ".jsonc"]) do |file|
      file.binmode
      file.write(source)
      file.close
      Auva.load(file.path)
    end
  end

  it "rejects malformed JSONC instead of loading what could be recovered" do
    expect { load_source('{"extends":"light","colors":{"accent":"#fff"') }.to raise_error(Auva::Error, /Expected }.*line 1/)
    expect { load_source("{}\ntrailing") }.to raise_error(Auva::Error, /line 2/)
    expect { load_source("{\"a\xff\":1}".b) }.to raise_error(Auva::Error, /UTF-8/)
    expect(load_source("// comment\n{\"extends\":\"light\",}")).to eq(Zaniah::Theme.light)
  end

  it "locates an unknown base theme" do
    expect { load_source("{\n\"extends\":\"nope\"}") }.to raise_error(Auva::Error, /extends must be dark.*line 2: extends/)
    expect(load_source('{"extends":null}')).to eq(Zaniah::Theme.dark)
  end

  it "rejects values that Zaniah cannot render" do
    {
      '{"shadows":{"sm":{"x":"a"}}}' => /finite number.*shadows.sm.x/,
      '{"shadows":{"sm":{"blur":-1}}}' => /nonnegative.*shadows.sm.blur/,
      '{"spacing":{"4":1e400}}' => /finite number.*spacing.4/,
      '{"typography":{"size_md":0}}' => /typography.size_md/,
      '{"motion":{"easing_standard":"bogus"}}' => /motion.easing_standard/
    }.each { |source, message| expect { load_source(source) }.to raise_error(Auva::Error, message) }
  end

  it "computes the known black and white ratio" do
    expect(Zaniah::Color.parse("#000").contrast_ratio(Zaniah::Color.parse("#fff"))).to eq(21.0)
  end

  it "composites transparent colors before measuring contrast" do
    theme = load_source('{"extends":"light","colors":{"background":"#fff","text":"#00000080","surface":"#00000000"}}')
    results = Auva.contrast(theme, pairs: [%w[text background], %w[text surface], %w[background background]])
    grey = Zaniah::Color.new(127 / 255.0, 127 / 255.0, 127 / 255.0, 1.0)
    expect(results[0].ratio).to be_within(0.001).of(grey.contrast_ratio("#fff"))
    expect(results[1].ratio).to be_within(0.001).of(results[0].ratio)
    expect(results[2].ratio).to eq(1.0)
  end

  it "suggests the nearest readable color for a pair that fails" do
    theme = load_source('{"extends":"light","colors":{"background":"#fff","text":"#999","accent":"#f97316","border":"#0000ff","surface":"#000"}}')
    results = Auva.contrast(theme, pairs: [%w[text background], %w[accent background], %w[border surface], %w[surface background]])
    expect(results.map(&:suggestion)).to match(["#757575", /\A#c[0-9a-f]{5}\z/, /ff\z/, nil])
    expect(Zaniah::Color.parse(results[1].suggestion).contrast_ratio("#fff")).to be_between(4.5, 4.7)
    expect(Zaniah::Color.parse(results[2].suggestion).contrast_ratio("#000")).to be_between(4.5, 4.7)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "tokens.jsonc")
      File.write(path, '{"extends":"light","colors":{"background":"#fff","text":"#999"}}')
      out = StringIO.new
      expect(Auva::CLI.run([path, "--check"], out: out)).to eq(0)
      expect(out.string).to include("text / background: 2.85:1 FAIL (try text #757575)\n")
    end
  end

  it "draws the sheet title and labels" do
    width, _height, pixels = Zaniah::PNG.decode(Auva::Preview.render(Zaniah::Theme.dark, category: :spacing, width: 320, height: 90))
    title = (32...60).flat_map { |y| (32...200).map { |x| pixels.byteslice((y * width + x) * 4, 4) } }
    expect(title.uniq.length).to be > 1
  end

  it "labels every color with its name and value" do
    scene = Zaniah::Platform::Headless::Window.new(width: 800, height: 480)
    scene.text_system = Auva::Png.text_system
    scene.draw { Auva::Preview.element(Auva.builtin("dark"), category: :colors) }
    scene.tick
    texts = scene.text_runs.map { |run| run[2] }
    expect(texts).to include(*Zaniah::Theme::Colors.members.map(&:to_s), "#2563a8", "#00000099")
  end

  it "exports only the requested category" do
    directory = Dir.mktmpdir("auva")
    expect(Auva::CLI.run(["--builtin", "dark", "--category", "spacing", "--export", directory])).to eq(0)
    expect(Dir.children(directory)).to eq(["spacing.png"])
    expect(Auva::CLI.run(["--builtin", "dark", "--category", "nope"], err: StringIO.new)).to eq(1)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "reports unusable arguments without a backtrace" do
    directory = Dir.mktmpdir("auva")
    file = File.join(directory, "file")
    File.write(file, "")
    [[], [directory], ["--themes", ","], ["--builtin", "dark", "--category", "colors", "--export", File.join(file, "sheets")]].each do |argv|
      err = StringIO.new
      expect(Auva::CLI.run(argv, out: StringIO.new, err: err)).to eq(1)
      expect(err.string).to start_with("auva: ")
    end
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    expect(yield).to be_truthy
  end

  it "keeps watching by modification time when native watching is unavailable" do
    allow(Zaniah::Platform).to receive(:watch).and_raise(Zaniah::Error, "no watcher")
    directory = Dir.mktmpdir("auva")
    path = File.join(directory, "tokens.jsonc")
    File.write(path, '{"extends":"light"}')
    watcher = Auva::Watcher.new(path)
    expect(watcher.error.message).to eq("no watcher")
    File.write(path, '{"extends":"dark"}')
    File.utime(Time.now + 10, Time.now + 10, path)
    expect(watcher.poll).to be(true)
    expect(watcher.theme).to eq(Zaniah::Theme.dark)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "repeats the check and reports errors while watching" do
    directory = Dir.mktmpdir("auva")
    path = File.join(directory, "tokens.jsonc")
    File.write(path, '{"extends":"light"}')
    out, err, status = StringIO.new, StringIO.new, nil
    thread = Thread.new { status = Auva::CLI.run([path, "--check", "--watch"], out: out, err: err) }
    wait_until { out.string.include?("watching") }
    File.write(path, "{")
    File.utime(Time.now + 10, Time.now + 10, path)
    wait_until { err.string.include?("Expected") }
    File.write(path, '{"extends":"light","colors":{"text":"#fff"}}')
    File.utime(Time.now + 20, Time.now + 20, path)
    wait_until { out.string.include?("text / background: 1.05:1 FAIL") }
    expect(out.string).to include("auva: updated\ntext / background")
    File.write(path, "{")
    File.utime(Time.now + 30, Time.now + 30, path)
    wait_until { err.string.lines.length == 2 }
    expect(err.string.lines.uniq).to match([/\Aauva: Expected/])
    thread.raise(Interrupt)
    thread.join
    expect(status).to eq(0)
    expect(out.string).to end_with("auva: stopped\n")
  ensure
    thread&.kill&.join
    FileUtils.remove_entry(directory) if directory
  end

  it "reports each error once while native watching is unavailable" do
    allow(Zaniah::Platform).to receive(:watch).and_raise(Zaniah::Error, "no watcher")
    directory = Dir.mktmpdir("auva")
    path = File.join(directory, "tokens.jsonc")
    File.write(path, '{"extends":"light"}')
    out, err, status = StringIO.new, StringIO.new, nil
    thread = Thread.new { status = Auva::CLI.run([path, "--watch"], out: out, err: err) }
    wait_until { out.string.include?("watching") }
    sleep 0.25
    expect(err.string).to eq("")
    File.write(path, "{")
    File.utime(Time.now + 10, Time.now + 10, path)
    wait_until { err.string.include?("Expected") }
    sleep 0.25
    expect(err.string.lines.length).to eq(1)
    thread.raise(Interrupt)
    thread.join
    expect(status).to eq(0)
  ensure
    thread&.kill&.join
    FileUtils.remove_entry(directory) if directory
  end

  it "writes deterministic category sheets" do
    expect(Auva::Png.text_system.font.family).to eq(Zaniah::TextSystem::FontDB.new(paths: []).find.family)
    directory = Dir.mktmpdir("auva")
    expect(Auva::CLI.run(["--builtin", "dark", "--export", File.join(directory, "nested")])).to eq(0)
    expect(Dir[File.join(directory, "nested", "*.png")].map { |path| File.basename(path) }).to include("colors.png", "typography.png", "buttons.png")
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "reports malformed shadow members as token errors" do
    file = Tempfile.new(["tokens", ".jsonc"])
    file.write('{"shadows":{"sm":{"wat":"x"}}}')
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /unknown token/)
  ensure
    file&.unlink
  end

  it "renders a named preview category" do
    expect(Auva::Preview.render(Zaniah::Theme.dark, category: :components).byteslice(0, 4)).to eq("\x89PNG".b)
    expect { Auva::Preview.render(Zaniah::Theme.dark, category: :unknown) }.to raise_error(Auva::Error)
  end

  it "builds a native preview element without requiring a window" do
    expect(Auva::Preview.element(Zaniah::Theme.dark, category: :components)).to be_a(Zaniah::Div)
    expect(Auva::Preview::COMPONENT_COUNT).to be >= 20
  end

  it "builds the full typography scale preview" do
    expect(Auva::Preview.element(Zaniah::Theme.dark, category: :typography)).to be_a(Zaniah::Div)
  end

  it "renders token categories from the active theme" do
    %i[spacing radii shadows motion buttons].each do |category|
      bytes = Auva::Preview.render(Zaniah::Theme.dark, category: category, width: 320, height: 240)
      expect(bytes.byteslice(0, 8)).to eq("\x89PNG\r\n\x1a\n".b)
      expect(bytes).to eq(Auva::Preview.render(Zaniah::Theme.dark, category: category, width: 320, height: 240))
    end
  end

  it "falls back when the native preview backend is unavailable" do
    output = StringIO.new
    allow(output).to receive(:tty?).and_return(true)
    allow(Auva::Preview).to receive(:show).and_raise(SystemCallError, "backend unavailable")
    expect(Auva::CLI.run(["--builtin", "dark"], out: output, err: StringIO.new)).to eq(0)
    expect(output.string).to include("loaded 1 theme")
  end

  it "draws text in the preview window" do
    shown = nil
    allow_any_instance_of(Zaniah::Platform::Headless::Window).to receive(:run) do |window|
      window.tick
      shown = window.text_runs.map { |run| run[2] }
      expect(window.text_system).to respond_to(:paint_line)
    end
    Auva::Preview.show(Zaniah::Theme.dark, category: :colors, backend: :headless)
    expect(shown).to include(a_string_including("colors"))
  end

  it "builds switchable theme tabs for the preview" do
    tabs = Auva::Preview.send(:build_theme_tabs, [["dark", Zaniah::Theme.dark], ["light", Zaniah::Theme.light]], :colors)
    expect(tabs).to be_a(Zaniah::UI::Tabs)
  end

  def w3c(space, components, **values) = load_tokens(JSON.generate(colors: {text: {"$value" => {colorSpace: space, components: components, **values}}})).colors.text

  # The textbook transfer function of sRGB, for channels from 0 to 1.
  def srgb(linear) = linear <= 0.0031308 ? linear * 12.92 : 1.055 * linear**(1 / 2.4) - 0.055

  it "follows the transfer curve of each color space" do
    curves = {
      "srgb-linear" => ->(level) { level }, "display-p3" => ->(level) { level <= 0.04045 ? level / 12.92 : ((level + 0.055) / 1.055)**2.4 },
      "a98-rgb" => ->(level) { level**(563 / 256.0) }, "rec2020" => ->(level) { level**2.4 }, "prophoto-rgb" => ->(level) { level <= 1 / 32.0 ? level / 16 : level**1.8 },
      "lab" => ->(level) { level <= 0.08 ? level * 100 / (24_389 / 27.0) : ((level * 100 + 16) / 116)**3 }
    }
    curves.each do |space, linear|
      [0, 0.001, 0.02, 0.03, 0.0325, 0.05, 0.09, 0.11, 0.5, 0.9].each do |level|
        components = space == "lab" ? [level * 100, 0, 0] : [level] * 3
        expect(w3c(space, components).to_a).to match([*[be_within(1e-4).of(srgb(linear.call(level)))] * 3, 1.0]), "#{space} #{level}"
      end
    end
  end

  it "mixes negative components instead of failing" do
    p3 = w3c("display-p3", [-0.5, 0.5, 0.5])
    half = ((0.5 + 0.055) / 1.055)**2.4
    expect(p3.to_a.first(3)).to match([0.0, be_within(1e-3).of(srgb(half * (1.0420571 + 0.0420569))), be_within(1e-3).of(srgb(half * (1.0982735 - 0.0786361 + 0.0196376)))])
    %w[a98-rgb rec2020 prophoto-rgb].each do |space|
      without, with = w3c(space, [0, 0.5, 0.5]), w3c(space, [-0.1, 0.5, 0.5])
      expect(with.r).to eq(0.0)
      expect(with.g).to be_between(without.g, without.g + 0.02)
    end
  end

  it "reads the hues of HSL and HWB" do
    rainbow = [[1, 0, 0], [1, 0.5, 0], [1, 1, 0], [0.5, 1, 0], [0, 1, 0], [0, 1, 0.5], [0, 1, 1], [0, 0.5, 1], [0, 0, 1], [0.5, 0, 1], [1, 0, 1], [1, 0, 0.5]]
    near = ->(channels) { [*channels.map { |channel| be_within(1e-6).of(channel) }, 1.0] }
    rainbow.each_with_index do |channels, index|
      expect(w3c("hsl", [index * 30, 100, 50]).to_a).to match(near.call(channels))
      expect(w3c("hwb", [index * 30 + 360, 0, 0]).to_a).to match(near.call(channels))
    end
    expect(w3c("hsl", [210, 60, 80]).to_a).to match(near.call([0.68, 0.8, 0.92]))
    expect(w3c("hsl", [210, 60, 20]).to_a).to match(near.call([0.08, 0.2, 0.32]))
    {[120, 20, 40] => [0.2, 0.6, 0.2], [120, 59.5, 40] => [0.595, 0.6, 0.595], [120, 60.3, 40.2] => [0.6] * 3, [120, 100, 300] => [0.25] * 3}.each do |components, channels|
      expect(w3c("hwb", components).to_a).to match(near.call(channels)), components.inspect
    end
  end

  it "limits the components of W3C colors" do
    expect(w3c("xyz-d65", [1000, 0, 0]).r).to eq(1.0)
    expect(w3c("srgb", [2, 0, 0], hex: "#123456", alpha: 0.5)).to eq(Zaniah::Color.parse("#123456").with_alpha(0.5))
    [["xyz-d65", [1000.5, 0, 0]], ["srgb", [1.5, 0, 0]], ["srgb", [-0.5, 0, 0]], ["oklab", ["1", 0, 0]], ["srgb", nil]].each do |space, components|
      expect { w3c(space, components) }.to raise_error(Auva::Error, /three components/), components.inspect
    end
    [-0.5, "1"].each { |alpha| expect { w3c("srgb", [0, 0, 0], alpha: alpha) }.to raise_error(Auva::Error, /alpha from 0 to 1/) }
    expect { w3c("cmyk", [0, 0, 0], hex: "nope") }.to raise_error(Auva::Error, /invalid color/)
  end

  it "says what is wrong with a token, and where" do
    {
      "[]" => "top-level tokens must be an object",
      '{"colors":5}' => "expected an object (line 1: colors)", '{"syntax":5}' => "expected an object (line 1: syntax)",
      '{"typography":5}' => "expected an object (line 1: typography)", '{"spacing":5}' => "expected an object (line 1: spacing)",
      '{"shadows":5}' => "expected an object (line 1: shadows)", '{"shadows":{"sm":5}}' => "expected an object (line 1: shadows.sm)",
      '{"typography":{"wat":1}}' => "unknown token: wat (line 1: typography.wat)", '{"radii":{"wat":1}}' => "unknown token: wat (line 1: radii.wat)",
      '{"shadows":{"wat":{}}}' => "unknown token: wat (line 1: shadows.wat)", '{"shadows":{"sm":{"color":"nope"}}}' => "invalid color (line 1: shadows.sm.color)",
      '{"shadows":{"sm":{"inset":"yes"}}}' => "expected a boolean (line 1: shadows.sm.inset)", '{"shadows":{"md":[]}}' => /one shadow per token/,
      '{"spacing":{"0x10":1}}' => "spacing key must be numeric (line 1: spacing.0x10)", '{"radii":{"md":"wide"}}' => "expected a finite number (line 1: radii.md)",
      '{"motion":{"easing_standard":5}}' => "invalid value (line 1: motion.easing_standard)", '{"motion":{"reduced":"yes"}}' => "invalid value (line 1: motion.reduced)",
      '{"typography":{"size_md":"big"}}' => "invalid value (line 1: typography.size_md)", '{"typography":{"size_md":1e400}}' => "invalid value (line 1: typography.size_md)",
      '{"spacing":{"4":{"value":"4","unit":"px"}}}' => /number with the unit px or rem/,
      "{\"spacing\":{\"4\":{\n\"$value\":\"20ms\"}}}" => /line 2: spacing\.4\.\$value/, "\n{\"colors\":{\"typo\":1}}" => /line 2: colors\.typo/, "\n{" => /line 2/,
      '{"palette":{"ink":"#fff"}}' => /unknown token category: palette/
    }.each { |source, message| expect { load_tokens(source) }.to raise_error(Auva::Error, message), source }
    expect { load_tokens("{\n\"radii\":{\"wat\":1}}") }.to raise_error(an_object_having_attributes(path: %w[radii wat], line: 2))
  end

  it "accepts every kind of token" do
    theme = load_tokens(<<~JSONC)
      { "radii": {"md": 3}, "spacing": {"12": 5, "99": 7}, "shadows": {"sm": {"color": "#123456", "inset": true}, "md": [{"inset": false}]}, "motion": {"reduced": false},
        "ink": {"$value": "#fff"}, "palette": {"deep": {"$value": "#000"}} }
    JSONC
    expect(theme.radii).to eq(Zaniah::Theme.dark.radii.merge(md: 3))
    expect(theme.spacing).to eq(Zaniah::Theme.dark.spacing.merge(12 => 5, 99 => 7))
    expect(theme.shadows[:sm]).to have_attributes(color: Zaniah::Color.parse("#123456"), inset: true)
    expect([theme.shadows[:md].inset, theme.motion.reduced]).to eq([false, false])
  end

  it "resolves long chains and many references" do
    chain = ->(length) { %({#{(1...length).map { |index| %("c#{index}": {"$value": "{c#{index + 1}}"}) }.join(",")}, "c#{length}": {"$value": "#123456"}, "colors": {"text": "{c1}"}}) }
    expect(load_tokens(chain.call(100)).colors.text).to eq(Zaniah::Color.parse("#123456"))
    expect { load_tokens(chain.call(101)) }.to raise_error(Auva::Error, /more than 100 nested references/)

    many = (0...150).to_h { |index| [index.to_s, index] }
    expect(load_tokens(JSON.generate(steps: many, spacing: many.to_h { |key, _| [key, "{steps.#{key}}"] })).spacing).to include(0 => 0, 149 => 149)
  end

  it "suggests the closer of a darker and a lighter color" do
    suggest = ->(text, background) { Auva.contrast(load_tokens(JSON.generate(colors: {text: text, background: background})), pairs: [%w[text background]]).first.suggestion }
    expect(suggest.call("#777777", "#ffffff")).to eq("#767676")
    expect([suggest.call("#a0a0a0", "#757575"), suggest.call("#404040", "#757575")]).to match([/\A#f[c-f]/, /\A#0[0-3]/])
  end

  # Draws a preview on a window without a screen.
  def window_for(theme, category, width: 800, height: 1200)
    window = Zaniah::Platform::Headless::Window.new(width: width, height: height)
    window.text_system = Auva::Png.text_system
    window.draw { Auva::Preview.element(theme, category: category) }
    window.tap(&:tick)
  end

  it "shows the values of every category" do
    theme = Zaniah::Theme.dark
    {
      typography: %w[xs sm md lg xl 2xl].flat_map { |size| [size, "Aa あいう漢字 — #{size}"] },
      spacing: theme.spacing.sort.first(8).map { |key, value| "spacing[#{key}] = #{value}" },
      radii: theme.radii.map { |name, radius| "radii.#{name} = #{radius}" },
      shadows: theme.shadows.keys.map { |name| "shadows.#{name}" },
      motion: ["duration_fast", "0.12", "duration_base", "0.18", "duration_slow", "0.28", "easing_standard", "ease_in_out", "easing_decelerate", "ease_out", "easing_accelerate", "ease_in", "reduced", "false"],
      buttons: %w[Primary Secondary Danger Disabled]
    }.each { |category, texts| expect(window_for(theme, category.to_s).text_runs.map { |run| run[2] }).to eq(["Auva · #{category}", *texts]) }

    gallery = window_for(theme, :components, height: 700)
    expect(gallery.text_runs.map { |run| run[2] }).to include("Auva · components (31)", "Button", "Primary", "Checkbox", "Accept")
    expect { Auva::Preview.element(theme, category: :nope) }.to raise_error(Auva::Error, /unknown preview category: nope/)
  end

  it "draws samples in the colors of the theme" do
    names = %i[accent surface surface_hover success]
    colors = names.zip(%w[#ff00ff #00ff01 #ffff02 #01ffff]).to_h
    theme = load_tokens(JSON.generate(extends: "light", colors: colors, spacing: {"0" => 100}))
    {colors: names, spacing: [:accent], radii: [:surface], shadows: [:surface], buttons: [:accent]}.each do |category, drawn|
      pixels = Zaniah::PNG.decode(Auva::Preview.render(theme, category: category)).last.unpack("N*").uniq
      expect(pixels).to include(*drawn.map { |name| "#{colors[name][1..]}ff".to_i(16) }), category.to_s
    end
  end

  it "writes a sheet for every category" do
    allow(Auva::Png).to receive(:write) { |_theme, path, category:| File.write(path, category) }
    Dir.mktmpdir do |directory|
      Auva::Preview.render_all(Zaniah::Theme.dark, File.join(directory, "sheets"))
      expect(Dir.children(File.join(directory, "sheets")).sort).to eq(Auva::Preview::CATEGORIES.map { |category| "#{category}.png" }.sort)
    end
  end

  # Opens the preview on a window without a screen, and yields the window in place of its loop.
  def show(theme, **options)
    allow_any_instance_of(Zaniah::Platform::Headless::Window).to receive(:run) { |window| yield window.tap(&:tick) }
    Auva::Preview.show(theme, backend: :headless, **options)
  end

  def click(window, text)
    x, y = window.text_runs.find { |run| run[2] == text }.first(2)
    position = Zaniah::Point.new(x + 2, y - 2)
    window.input(Zaniah::Input::MouseDown.new(position: position, button: :left, modifiers: [], click_count: 1))
    window.input(Zaniah::Input::MouseUp.new(position: position, button: :left, modifiers: []))
    window.tick
  end

  it "switches between the themes of a preview" do
    dark, light = Zaniah::Theme.dark, Zaniah::Theme.light
    background = ->(window) { window.device.pixels.byteslice(-4, 4).unpack("C4") }
    expected = ->(theme) { theme.colors.background.to_a.map { |channel| (channel * 255).round } }
    show(dark, category: :radii, themes: [["dark", dark], ["light", light]]) do |window|
      expect(window.text_runs.map { |run| run[2] }).to include("dark", "light", "Auva · radii")
      expect(background.call(window)).to eq(expected.call(dark))
      click(window, "light")
      expect(background.call(window)).to eq(expected.call(light))
      expect(window.app.global(:theme)).to eq(light)
    end
    show(light, category: :radii, themes: [["light", light]]) do |window|
      expect(window.text_runs.map { |run| run[2] }).to start_with("Auva · radii")
      expect(window.app.global(:theme)).to eq(light)
    end
  end

  it "redraws the preview when the token file changes" do
    watcher = double(theme: Zaniah::Theme.light, error: nil)
    allow(watcher).to receive(:poll).and_return(false, true, false)
    background = ->(window) { window.device.pixels.byteslice(-4, 4).unpack("C3").sum }
    show(Zaniah::Theme.dark, category: :radii, watcher: watcher) do |window|
      expect(background.call(window)).to be < 380
      2.times { window.tick }
      expect(background.call(window)).to be > 380
      expect(window.app.global(:theme)).to eq(Zaniah::Theme.light)
    end
  end

  it "loads a changed token file once" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "tokens.jsonc")
      change = lambda do |source, seconds|
        File.write(path, source)
        File.utime(Time.at(1_000_000 + seconds), Time.at(1_000_000 + seconds), path)
      end
      change.call('{"extends":"light"}', 0)
      events = []
      native = double
      allow(native).to receive(:poll).with(timeout: 0) { events.shift(1) }
      allow(Zaniah::Platform).to receive(:watch).with(directory, latency: 0.1).and_return(native)

      watcher = Auva::Watcher.new(path, theme: Zaniah::Theme.high_contrast)
      expect([watcher.poll, watcher.theme, watcher.error]).to eq([false, Zaniah::Theme.high_contrast, nil])
      change.call("{", 1)
      expect([watcher.poll, watcher.theme, watcher.error]).to match([false, Zaniah::Theme.high_contrast, Auva::Error])
      change.call('{"extends":"light"}', 2)
      expect([watcher.poll, watcher.theme, watcher.error, watcher.poll]).to eq([true, Zaniah::Theme.light, nil, false])

      # A second write within the resolution of the modification time.
      change.call('{"extends":"dark"}', 2)
      events << double(path: File.join(directory, "other")) << double(path: path)
      expect([watcher.poll, watcher.theme]).to eq([false, Zaniah::Theme.light])
      expect([watcher.poll, watcher.theme]).to eq([true, Zaniah::Theme.dark])
      File.delete(path)
      expect([watcher.poll, watcher.theme, watcher.error]).to eq([false, Zaniah::Theme.dark, nil])
    end
  end

  def run_cli(*arguments, tty: false)
    out, err = StringIO.new, StringIO.new
    allow(out).to receive(:tty?).and_return(tty)
    code = nil
    thread = Thread.new { code = Auva::CLI.run(arguments, out: out, err: err) }
    expect(thread.join(20)).to be_truthy, "still running"
    [code, out.string, err.string]
  ensure
    thread&.kill&.join
  end

  it "checks contrast from the command line" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "tokens.jsonc")
      File.write(path, '{"extends":"light","colors":{"background":"#fff","text":"#999"}}')
      expect(run_cli(path)).to eq([0, "auva: loaded 1 theme(s)\n", ""])
      expect(run_cli("--themes", "dark, light")).to eq([0, "auva: loaded 2 theme(s)\n", ""])
      expect(run_cli(path, "--check")).to match([0, /\Atext \/ background: 2\.85:1 FAIL \(try text #757575\)\n(?:.+\n){5}\z/, ""])
      expect(run_cli(path, "--strict")).to match([1, /\Atext \/ background: 2\.85:1 FAIL/, ""])
      expect(run_cli("--builtin", "high_contrast", "--strict")).to match([0, /AAA/, ""])
      expect(run_cli(path, "--check", "--watch", "--no-watch").first).to eq(0)
      expect(run_cli("--builtin", "dark", "--check", "--watch", path).first).to eq(0)
    end
    expect { expect { Auva::CLI.run(["--help"]) }.to raise_error(SystemExit) }.to output(/\AUsage: auva \[TOKENS\.jsonc\] \[options\]/).to_stdout
  end

  it "opens the preview on a terminal" do
    shown = []
    allow(Auva::Preview).to receive(:show) { |theme, **options| shown << [theme, options] }
    Dir.mktmpdir do |directory|
      path = File.join(directory, "tokens.jsonc")
      File.write(path, '{"extends":"light"}')
      [[path], [path, "--no-watch", "--category", "radii"], ["--themes", "dark,light"]].each { |arguments| expect(run_cli(*arguments, tty: true)).to eq([0, "", ""]) }
    end
    expect(shown.map(&:first)).to eq([Zaniah::Theme.light, Zaniah::Theme.light, Zaniah::Theme.dark])
    expect(shown.map(&:last)).to match([
      {category: :colors, watcher: an_instance_of(Auva::Watcher), title: "Auva · file", themes: nil}, {category: :radii, watcher: nil, title: "Auva · file", themes: nil},
      {category: :colors, watcher: nil, title: "Auva · dark", themes: [["dark", Zaniah::Theme.dark], ["light", Zaniah::Theme.light]]}
    ])
    allow(Auva::Preview).to receive(:show).and_raise(Zaniah::Error, "no display")
    expect(run_cli("--builtin", "dark", tty: true)).to eq([0, "auva: loaded 1 theme(s)\n", "auva: preview unavailable: no display\n"])
  end
end
