load("../core.star", "dep_root", "fix_shebangs", "note", "project_dir")
load("../sys-libs.star", "check", "env_for", "gem_build_flags")

# A Ruby application installed with Bundler from its Gemfile.lock (fetch.gems, `bundler.deps`):
#   $out/lib/<name>/                the application tree, gems under vendor/bundle (deployment layout)
#   $out/bin/<exe>                  stubs that start our ruby with that bundle and load exe/<exe>
# Native extensions compile with the cc on PATH (mkmf takes CC from rbconfig, which says "cc").
# Gems that can link one of our libraries (a dependency, from [pin] sys) get `bundle config
# build.<gem>` flags and env from sys-libs.star.
OPTIONS = {
    "without": {"default": ["development", "test"], "doc": "Gemfile groups to leave out"},
    "test": {"default": None, "type": "list", "doc": "command run under `bundle exec` as the test (null: none, test gems are usually in `without`)"},
    "flags": {"default": [], "doc": "extra arguments for bundle install"},
}

def _app_dir(c):
    return "%s/lib/%s" % (c.out, c.spec["name"])

# mkmf runs on the host ruby but must describe the target: its rbconfig.rb first on RUBYLIB,
# copied out so the host ruby does not pick up the target's .so files beside it
def _cross_rbconfig(c):
    if not c.platform.cross:
        return
    target = glob(dep_root(c, "ruby", "extensions compile against the target ruby") + "/lib/ruby/*/*/rbconfig.rb")[0]
    dir = c.build + "/cross-rbconfig"
    mkdir(dir)
    cp(target, dir)
    setenv(RUBYLIB = ":".join([dir] + [p for p in getenv("RUBYLIB", "").split(":") if p != ""]))

# copy the source to its final place, put the fetched gems and checksummed lock beside it, and
# configure bundler entirely through BUNDLE_* env (no .bundle/config to clean up afterwards)
def _setup(c):
    o = c.options.bundler
    app = _app_dir(c)
    cp("-r", project_dir(c, "bundler") + "/.", app)
    mkdir("vendor")
    cp("-rL", o.deps + "/vendor/cache", "vendor/cache")
    cp("-f", o.deps + "/Gemfile.lock", "Gemfile.lock")
    sh("chmod -R u+w vendor Gemfile.lock")
    setenv(
        BUNDLE_PATH = app + "/vendor/bundle",
        BUNDLE_CACHE_PATH = app + "/vendor/cache",
        BUNDLE_FROZEN = "true",
        BUNDLE_WITHOUT = ":".join(o.without),
        BUNDLE_JOBS = c.njobs,
        BUNDLE_RETRY = "0",
        BUNDLE_USER_HOME = c.build + "/bundle-home",
        GEM_HOME = c.build + "/gem-home",
        MAKEFLAGS = "-j%d" % c.njobs,
    )
    check(app, c.spec.get("sys"))
    setenv(**env_for("gems", c.deps))
    setenv(**_gem_build_env(c.deps))
    _cross_rbconfig(c)

def _workdir(c):
    return _app_dir(c)

# unpack the cached .gem files into vendor/bundle, compiling native extensions
def _build(c):
    sh("bundle install --local --no-cache $flags", flags = c.options.bundler.flags)

    # the .gem archives, bundler's download cache and extension build logs and mkmf Makefiles (which embed the build dir)
    junk = (
        glob("vendor/bundle/ruby/*/cache", dirs = True) +
        glob("vendor/bundle/ruby/*/extensions/**/gem_make.out") +
        glob("vendor/bundle/ruby/*/extensions/**/mkmf.log") +
        glob("vendor/bundle/ruby/*/gems/*/ext/**/Makefile")
    )
    rm("-rf", "vendor/cache", junk)
    fix_shebangs("vendor/bundle", c.njobs)

# `bundler.test`: a command run with `bundle exec` (off by default: test gems are in `without`)
def _test(c):
    command = c.options.bundler.test
    if command != None:
        sh("bundle exec $command")

# bin/<name> for each `bin` of the spec
def _install(c):
    app = _app_dir(c)
    ruby = dep_root(c, "ruby", "the bin stubs run the target ruby")
    mkdir(c.out + "/bin")
    for name in c.spec.get("bin") or []:
        f = "%s/bin/%s" % (c.out, name)
        write(f, _bin_stub(c, name, app, ruby))
        chmod("+x", f)

# BUNDLE_BUILD__<GEM> is how `bundle config build.<gem> <flags>` reaches `gem install` without a config file
def _gem_build_env(deps):
    flags = gem_build_flags(deps)
    if flags:
        note("sys-libs", " ".join(list(flags)))
    return {"BUNDLE_BUILD__" + gem.upper().replace("-", "___"): value for gem, value in flags.items()}

# a ruby script that activates the bundle and loads the application's own executable, the app
# dir found from the stub's own location
def _bin_stub(c, name, app, ruby):
    exe = [p for p in ["%s/%s/%s" % (app, d, name) for d in ("exe", "bin")] if exists(p)][0]
    return "\n".join([
        "#!%s/bin/ruby" % ruby,
        "app = File.expand_path('../%s', __dir__)" % app.removeprefix(c.out + "/"),
        "ENV['BUNDLE_GEMFILE'] = \"#{app}/Gemfile\"",
        "ENV['BUNDLE_PATH'] = \"#{app}/vendor/bundle\"",
        "ENV['BUNDLE_WITHOUT'] = '%s'" % ":".join(c.options.bundler.without),
        "ENV['BUNDLE_FROZEN'] = 'true'",
        "require 'bundler/setup'",
        "load \"#{app}/%s\"" % exe.removeprefix(app + "/"),
    ])

bundler = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
