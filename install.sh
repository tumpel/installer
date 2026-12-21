#!/bin/sh
set -eu

repo=tumpel/supervisor
asset=tumpel-supervisor-x86_64-linux
packages="ca-certificates curl dbus-user-session iproute2 nftables sudo tar"
grant=/etc/sudoers.d/tumpel-installer
delegate_dir=/etc/systemd/system/user@.service.d
delegate_file=$delegate_dir/tumpel-delegate.conf

user=tumpel
version=
endpoint=
token_file=
staged_token=

usage() {
	cat <<EOF
Usage: install.sh [--user NAME] [--version VERSION] [--endpoint URL --token-file PATH|-]

Prepares this machine as a tumpel host. Run it as root.

  --user NAME         the non-root user that runs the supervisor (default: tumpel)
  --version VERSION   a tumpel-supervisor release such as 0.3.0 or 0.3.0-rc.12 (default: the latest stable release)
  --endpoint URL      the control plane to enrol with; needs --token-file
  --token-file PATH   a file holding an enrolment token, or - for stdin; needs --endpoint
EOF
}

fail() {
	printf 'install.sh: %s\n' "$*" >&2
	exit 1
}

say() {
	printf 'install.sh: %s\n' "$*" >&2
}

while [ $# -gt 0 ]; do
	case $1 in
	--user)
		[ $# -ge 2 ] || fail "--user needs a value"
		user=$2
		shift 2
		;;
	--version)
		[ $# -ge 2 ] || fail "--version needs a value"
		version=${2#v}
		shift 2
		;;
	--endpoint)
		[ $# -ge 2 ] || fail "--endpoint needs a value"
		endpoint=$2
		shift 2
		;;
	--token-file)
		[ $# -ge 2 ] || fail "--token-file needs a value"
		token_file=$2
		shift 2
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		usage >&2
		fail "unknown argument $1"
		;;
	esac
done

if [ -n "$endpoint" ] && [ -z "$token_file" ]; then
	fail "--endpoint needs --token-file"
fi
if [ -n "$token_file" ] && [ -z "$endpoint" ]; then
	fail "--token-file needs --endpoint"
fi
if [ -n "$token_file" ] && [ "$token_file" != - ] && [ ! -r "$token_file" ]; then
	fail "cannot read the token file $token_file"
fi

[ "$(id -u)" -eq 0 ] || fail "this script installs packages and creates a user, so it runs as root"
[ "$user" != root ] || fail "the supervisor runs as a non-root user; pass --user NAME"
[ "$(uname -m)" = x86_64 ] || fail "this machine is $(uname -m); tumpel hosts are x86_64 only"
[ -c /dev/kvm ] || fail "/dev/kvm is missing; enable virtualisation in the firmware (or nested virtualisation on a VM) and rerun"
[ -d /run/systemd/system ] || fail "systemd is not running; tumpel hosts need systemd"
[ -f /sys/fs/cgroup/cgroup.controllers ] || fail "this machine does not run the unified cgroup v2 hierarchy"

cleanup() {
	rm -f "$grant"
	if [ -n "$staged_token" ]; then
		rm -f "$staged_token"
	fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

missing=
for package in $packages; do
	if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'install ok installed'; then
		missing="$missing $package"
	fi
done
if [ -n "$missing" ]; then
	command -v apt-get >/dev/null 2>&1 || fail "missing packages:$missing; install them and rerun"
	say "installing$missing"
	DEBIAN_FRONTEND=noninteractive apt-get update -q
	# shellcheck disable=SC2086
	DEBIAN_FRONTEND=noninteractive apt-get install -q -y --no-install-recommends $missing
fi

if ! id -u "$user" >/dev/null 2>&1; then
	say "creating user $user"
	useradd --create-home --shell /bin/bash "$user"
fi
uid=$(id -u "$user")
home=$(getent passwd "$user" | cut -d: -f6)
[ "$uid" -ne 0 ] || fail "user $user has uid 0; pass a non-root user"
[ -d "$home" ] || fail "user $user has no home directory at $home"

loginctl enable-linger "$user"
systemctl start "user@$uid.service"

controllers=/sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/cgroup.controllers
if ! grep -qw memory "$controllers"; then
	say "delegating the memory controller to user managers"
	mkdir -p "$delegate_dir"
	printf '[Service]\nDelegate=pids memory cpu\n' >"$delegate_file"
	systemctl daemon-reload
	systemctl restart "user@$uid.service"
	grep -qw memory "$controllers" || fail "user@$uid.service still runs without the memory controller after $delegate_file"
fi

staging=$home/.cache/tumpel-installer
mkdir -p "$staging"
chown "$user:" "$home/.cache" "$staging"

if [ -n "$version" ]; then
	base=https://github.com/$repo/releases/download/v$version
	say "downloading tumpel-supervisor $version"
else
	base=https://github.com/$repo/releases/latest/download
	say "downloading the latest tumpel-supervisor"
fi
curl -fsSL --proto '=https' -o "$staging/$asset" "$base/$asset"
curl -fsSL --proto '=https' -o "$staging/$asset.sha256" "$base/$asset.sha256"
(cd "$staging" && sha256sum --quiet -c "$asset.sha256") || fail "$asset does not match its published sha256"
chown "$user:" "$staging/$asset" "$staging/$asset.sha256"
chmod 0755 "$staging/$asset"

printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$user" >"$grant"
chmod 0440 "$grant"
visudo -cqf "$grant" || fail "the temporary sudoers file $grant does not parse"

set -- install
if [ -n "$endpoint" ]; then
	if [ "$token_file" = - ]; then
		set -- "$@" --endpoint "$endpoint" --token-file -
	else
		staged_token=$staging/token
		install -m 0600 -o "$user" /dev/null "$staged_token"
		cat "$token_file" >"$staged_token"
		set -- "$@" --endpoint "$endpoint" --token-file "$staged_token"
	fi
fi

say "running tumpel-supervisor install as $user"
cd "$home"
runuser -u "$user" -- env -i \
	HOME="$home" \
	USER="$user" \
	LOGNAME="$user" \
	PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
	XDG_RUNTIME_DIR="/run/user/$uid" \
	DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
	"$staging/$asset" "$@"

rm -f "$staging/$asset" "$staging/$asset.sha256"
say "done; $user runs tumpel-supervisor from $home/.local/bin"
