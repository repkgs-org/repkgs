# OpenSSL's default configuration is the machine's OPENSSLDIR/openssl.cnf when there is one, else
# the package's own etc/ssl/openssl.cnf next to the loaded libcrypto, so `openssl req` works where
# /etc/ssl has none (a build). OPENSSL_CONF still wins; OPENSSLDIR stays the machine's /etc/ssl
load("checks.star", "done", "expect")

_ARGS = "req -verbose -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=t -days 1".split(" ")

# the configuration that a run says it uses, and if it ended well
def _used(r):
    m = re_find("Using configuration from (\\S+)", r.out + r.err)
    return m[1] if m else "", r.code == 0

def main():
    openssl = getenv("pkg") + "/bin/openssl"
    cnf = getenv("pkg") + "/etc/ssl/openssl.cnf"
    dir = sh_out("env -i $openssl version -d")
    expect("OPENSSLDIR is the machine's: " + dir, dir == 'OPENSSLDIR: "/etc/ssl"')
    cd(getenv("NIX_BUILD_TOP"))

    # no /etc/ssl/openssl.cnf here: the package's own
    r = sh_result("env -i $openssl $_ARGS -keyout k.pem -out c.pem")
    own, ok = _used(r)
    expect("req works with no OPENSSL_CONF: " + r.out + r.err, ok)
    expect("without the machine's, the configuration is the package's: " + own, own and realpath(own) == realpath(cnf))

    # the machine's /etc/ssl/openssl.cnf, when there is one, in a private mount namespace. This text
    # is for the sh in there, which has no PATH
    script = '''set -e
mount=$1 mkdir=$2 cp=$3 env=$4 openssl=$5 cnf=$6; shift 6
"$mount" -t tmpfs none /etc; "$mkdir" /etc/ssl; "$cp" "$cnf" /etc/ssl/openssl.cnf
exec "$env" -i "$openssl" "$@" -keyout k3.pem -out c3.pem'''
    tools = [which(n) for n in ["mount", "mkdir", "cp", "env"]]
    r = sh_result("env -i $unshare -rm $sh -c $script sh $tools $openssl $cnf $_ARGS", unshare = which("unshare"), sh = which("sh"))
    machine, ok = _used(r)
    expect("with the machine's, the configuration is /etc/ssl/openssl.cnf: %s %s" % (machine, r.err), ok and machine == "/etc/ssl/openssl.cnf")

    r = sh_result("env -i OPENSSL_CONF=/dev/null $openssl $_ARGS -keyout k2.pem -out c2.pem")
    conf, ok = _used(r)
    expect("OPENSSL_CONF still wins: " + r.out + r.err, ok and conf == "/dev/null")
    done()
