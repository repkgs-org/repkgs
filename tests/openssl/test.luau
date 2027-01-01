--!strict
-- OpenSSL reads the machine's /etc/ssl/openssl.cnf if there is one, else etc/ssl/openssl.cnf of its own
-- package, so that `openssl req` works in a sandbox. OPENSSL_CONF wins over both
local check = require "@builder/check"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	local openssl = t.pkg / "bin/openssl"
	local dir = b.output { "env -i ? version -d", openssl }
	t.eq("OPENSSLDIR is the machine's", dir, 'OPENSSLDIR: "/etc/ssl"')

	-- Creates a certificate and returns the configuration file that was used
	local request =
		strings.words "req -verbose -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=t -days 1 -keyout k.pem -out c.pem"
	local function used(what: string, program: { any }): string
		local r = b.try(program :: any)
		t.ok(`{what}: {r.out}{r.err}`, r.code == 0)
		return string.match(r.out .. r.err, "Using configuration from (%S+)") or ""
	end

	local own = t.pkg / "etc/ssl/openssl.cnf"
	-- The sandbox has no /etc/ssl/openssl.cnf
	local alone = used("req works with no OPENSSL_CONF", { "env", "-i", openssl, request })
	t.ok(`without the machine's, the configuration is the package's: {alone}`, b.path(alone):real() == own:real())

	-- With /etc/ssl/openssl.cnf, created in a private mount namespace
	local script =
		'mount -t tmpfs none /etc && mkdir /etc/ssl && cp "$1" /etc/ssl/openssl.cnf && shift && exec env -i "$@"'
	local machine = used("req works with the machine's", {
		{ "unshare", "-rm", "sh", "-c", script, "sh" } :: { any },
		own,
		openssl,
		request,
	})
	t.eq("with the machine's, that is the configuration", machine, "/etc/ssl/openssl.cnf")

	local given = used("req works with OPENSSL_CONF", { "env", "-i", "OPENSSL_CONF=/dev/null", openssl, request })
	t.eq("OPENSSL_CONF still wins", given, "/dev/null")
end
