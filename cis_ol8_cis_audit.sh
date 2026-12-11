#!/usr/bin/env bash
# CIS Oracle Linux 8 Benchmark v4.0.0 - Read-only audit starter
# Target: Oracle Linux 8.x (CIS benchmark tested on OL 8.10)
# Profile: Level 1 Server checks plus selected Level 2 checks.
# This script DOES NOT remediate or modify system configuration.
# Run as root for complete evidence. Manual checks are reported separately.
#
# Usage:
#   sudo bash cis_ol8_cis_audit.sh
#   sudo bash cis_ol8_cis_audit.sh --help
#
# Output:
#   ./cis_ol8_audit_<hostname>_<timestamp>/report.txt
#   ./cis_ol8_audit_<hostname>_<timestamp>/results.csv

set -uo pipefail
export LC_ALL=C
umask 077

PROFILE="Level 1 Server + selected Level 2 Server"
OUTDIR=""
while (($#)); do
  case "$1" in
    -o|--output)
      [[ $# -ge 2 ]] || { echo "Missing directory after $1"; exit 2; }
      OUTDIR=$2; shift 2 ;;
    -h|--help)
      sed -n '1,22p' "$0"; exit 0 ;;
    *)
      echo "Unknown option: $1"; echo "Use --help"; exit 2 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Run as root: sudo bash $0" >&2
  exit 1
fi

if [[ ! -r /etc/os-release ]] || ! grep -qE '^ID="?ol"?$' /etc/os-release || \
   ! grep -qE '^VERSION_ID="?8([.]|")' /etc/os-release; then
  echo "ERROR: This script targets Oracle Linux 8 only." >&2
  exit 1
fi

HOST=$(hostname -s 2>/dev/null || hostname)
STAMP=$(date +%Y%m%d_%H%M%S)
OUTDIR=${OUTDIR:-"./cis_ol8_audit_${HOST}_${STAMP}"}
mkdir -p "$OUTDIR" || exit 1
REPORT="$OUTDIR/report.txt"
CSV="$OUTDIR/results.csv"
: > "$REPORT"
printf '"CIS_ID","Profile","Assessment","Result","Recommendation","Evidence"\n' > "$CSV"

PASS_COUNT=0
FAIL_COUNT=0
MANUAL_COUNT=0
NA_COUNT=0
TOTAL=0

csv_quote() {
  local s=${1//$'\r'/}
  s=${s//\"/\"\"}
  printf '"%s"' "$s"
}

record() {
  local id=$1 profile=$2 assessment=$3 result=$4 title=$5 evidence=$6
  TOTAL=$((TOTAL + 1))
  case "$result" in
    PASS) PASS_COUNT=$((PASS_COUNT + 1)) ;;
    FAIL) FAIL_COUNT=$((FAIL_COUNT + 1)) ;;
    MANUAL) MANUAL_COUNT=$((MANUAL_COUNT + 1)) ;;
    N/A) NA_COUNT=$((NA_COUNT + 1)) ;;
  esac
  printf '%-12s %-8s %-9s %-6s %s | %s\n' "$id" "$profile" "$assessment" "$result" "$title" "$evidence" | tee -a "$REPORT"
  {
    csv_quote "$id"; printf ','
    csv_quote "$profile"; printf ','
    csv_quote "$assessment"; printf ','
    csv_quote "$result"; printf ','
    csv_quote "$title"; printf ','
    csv_quote "$evidence"; printf '\n'
  } >> "$CSV"
}

check() {
  local id=$1 profile=$2 assessment=$3 title=$4
  shift 4
  local evidence result
  if evidence=$("$@" 2>&1); then result=PASS; else result=FAIL; fi
  [[ -n $evidence ]] || evidence="Check returned no evidence"
  record "$id" "$profile" "$assessment" "$result" "$title" "$evidence"
}

manual() {
  record "$1" "$2" "Manual" "MANUAL" "$3" "$4"
}

na() {
  record "$1" "$2" "Automated" "N/A" "$3" "$4"
}

has_pkg() { rpm -q "$1" >/dev/null 2>&1; }
service_enabled() { systemctl is-enabled "$1" 2>/dev/null | grep -qx enabled; }
service_active() { systemctl is-active "$1" 2>/dev/null | grep -qx active; }
sysctl_is() {
  local key=$1 expected=$2 actual
  actual=$(sysctl -n "$key" 2>/dev/null) || return 1
  [[ "$actual" == "$expected" ]] || { echo "$key=$actual (expected $expected)"; return 1; }
  echo "$key=$actual"
}
file_mode_le() {
  local path=$1 max=$2 mode
  [[ -e $path ]] || { echo "$path does not exist"; return 1; }
  mode=$(stat -Lc '%a' "$path" 2>/dev/null) || return 1
  (( 8#$mode <= 8#$max )) || { echo "$path mode=$mode (expected no broader than $max)"; return 1; }
  echo "$path mode=$mode"
}
sshd_value() {
  local key=$1 expected=$2 value
  command -v sshd >/dev/null 2>&1 || { echo "sshd command unavailable"; return 1; }
  value=$(sshd -T 2>/dev/null | awk -v k="$key" '$1==k {print $2; exit}')
  [[ -n $value && "$value" == "$expected" ]] || { echo "sshd $key=${value:-unknown} (expected $expected)"; return 1; }
  echo "sshd $key=$value"
}
check_sysctl_persistent() {
  local key=$1 expected=$2
  local live
  live=$(sysctl -n "$key" 2>/dev/null) || { echo "$key unavailable"; return 1; }
  [[ "$live" == "$expected" ]] || { echo "$key runtime=$live (expected $expected)"; return 1; }
  # Confirm at least one active sysctl configuration line declares expected value.
  if grep -RhsE "^[[:space:]]*${key//./\\.}[[:space:]]*=[[:space:]]*${expected}([[:space:]]|$)" \
      /etc/sysctl.conf /etc/sysctl.d /usr/lib/sysctl.d 2>/dev/null | grep -q .; then
    echo "$key runtime=$live; persistent declaration found"
  else
    echo "$key runtime=$live; persistent declaration not verified"
    return 1
  fi
}

{
  echo "CIS Oracle Linux 8 Benchmark v4.0.0 - Read-only Configuration Audit"
  echo "Host: $(hostname -f 2>/dev/null || hostname)"
  echo "OS: $(. /etc/os-release; echo "${PRETTY_NAME:-unknown}")"
  echo "Kernel: $(uname -r)"
  echo "Date: $(date -Is)"
  echo "Profile: $PROFILE"
  echo "Note: Manual checks are not included in automated PASS/FAIL totals."
  echo
  printf '%-12s %-8s %-9s %-6s %s\n' "CIS_ID" "PROFILE" "TYPE" "RESULT" "RECOMMENDATION | EVIDENCE"
} | tee -a "$REPORT"

# 1 - Initial Setup / filesystem / boot / mandatory access control
check "1.3.1" "L1" "Automated" "Ensure AIDE is installed" has_pkg aide
check "1.4.1" "L1" "Automated" "Ensure bootloader password is set (presence check)" \
  bash -c 'grep -Eq "^[[:space:]]*GRUB2_PASSWORD=" /boot/grub2/user.cfg 2>/dev/null && echo "GRUB2_PASSWORD entry exists"'
check "1.5.1" "L1" "Automated" "Ensure address space layout randomization is enabled" \
  bash -c 'v=$(sysctl -n kernel.randomize_va_space 2>/dev/null); [[ "$v" == 2 ]] && echo "kernel.randomize_va_space=$v"'
check "1.5.2" "L1" "Automated" "Ensure ptrace scope is restricted" \
  bash -c 'v=$(sysctl -n kernel.yama.ptrace_scope 2>/dev/null); [[ "$v" =~ ^[1-3]$ ]] && echo "kernel.yama.ptrace_scope=$v"'
check "1.5.3" "L1" "Automated" "Ensure core dumps are restricted" \
  bash -c 'grep -RqsE "^[[:space:]]*\\*?[[:space:]]*hard[[:space:]]+core[[:space:]]+0([[:space:]]|$)" /etc/security/limits.conf /etc/security/limits.d 2>/dev/null && echo "hard core limit 0 configured"'
check "1.6.1" "L1" "Automated" "Ensure SELinux is installed" has_pkg libselinux
check "1.6.2" "L1" "Automated" "Ensure SELinux is not disabled in boot parameters" \
  bash -c '! grep -Eq "(^|[[:space:]])(selinux=0|enforcing=0)([[:space:]]|$)" /proc/cmdline && echo "No selinux=0 or enforcing=0 boot parameter"'
check "1.6.3" "L1" "Automated" "Ensure SELinux is enforcing" \
  bash -c '[[ $(getenforce 2>/dev/null) == Enforcing ]] && echo "SELinux=$(getenforce)"'

# 2 - Services
check "2.1.1" "L1" "Automated" "Ensure xinetd is not installed" \
  bash -c '! rpm -q xinetd >/dev/null 2>&1 && echo "xinetd not installed"'
check "2.1.2" "L1" "Automated" "Ensure telnet-server is not installed" \
  bash -c '! rpm -q telnet-server >/dev/null 2>&1 && echo "telnet-server not installed"'
check "2.1.3" "L1" "Automated" "Ensure rsh-server is not installed" \
  bash -c '! rpm -q rsh-server >/dev/null 2>&1 && echo "rsh-server not installed"'
check "2.1.4" "L1" "Automated" "Ensure vsftpd is not installed" \
  bash -c '! rpm -q vsftpd >/dev/null 2>&1 && echo "vsftpd not installed (validate business need if installed)"'
check "2.2.1" "L1" "Automated" "Ensure chrony is installed" has_pkg chrony
check "2.2.2" "L1" "Automated" "Ensure chronyd is enabled" service_enabled chronyd
check "2.2.3" "L1" "Automated" "Ensure chronyd is active" service_active chronyd
check "2.3.1" "L1" "Automated" "Ensure time synchronization is configured" \
  bash -c 'systemctl is-active --quiet chronyd && echo "chronyd active"'

# 3 - Network configuration
check "3.1.2" "L1" "Automated" "Ensure wireless interfaces are not available (module check)" \
  bash -c '! modprobe -n -v cfg80211 2>/dev/null | grep -qv "/bin/true\\|install /bin/false" && echo "cfg80211 unavailable/disabled"'
check "3.1.3" "L1" "Automated" "Ensure Bluetooth service is not in use" \
  bash -c '! systemctl is-enabled bluetooth.service >/dev/null 2>&1 && ! systemctl is-active bluetooth.service >/dev/null 2>&1 && echo "Bluetooth service not enabled or active"'
check "3.3.1.1" "L1" "Automated" "Ensure net.ipv4.ip_forward is configured" check_sysctl_persistent net.ipv4.ip_forward 0
check "3.3.1.4" "L1" "Automated" "Ensure IPv4 send redirects are disabled" check_sysctl_persistent net.ipv4.conf.all.send_redirects 0
check "3.3.1.5" "L1" "Automated" "Ensure default IPv4 send redirects are disabled" check_sysctl_persistent net.ipv4.conf.default.send_redirects 0
check "3.3.1.8" "L1" "Automated" "Ensure IPv4 accept redirects are disabled" check_sysctl_persistent net.ipv4.conf.all.accept_redirects 0
check "3.3.1.9" "L1" "Automated" "Ensure default IPv4 accept redirects are disabled" check_sysctl_persistent net.ipv4.conf.default.accept_redirects 0
check "3.3.1.12" "L1" "Automated" "Ensure IPv4 reverse path filtering is enabled" check_sysctl_persistent net.ipv4.conf.all.rp_filter 1
check "3.3.1.13" "L1" "Automated" "Ensure default IPv4 reverse path filtering is enabled" check_sysctl_persistent net.ipv4.conf.default.rp_filter 1
check "3.3.1.14" "L1" "Automated" "Ensure IPv4 source route acceptance is disabled" check_sysctl_persistent net.ipv4.conf.all.accept_source_route 0
check "3.3.1.15" "L1" "Automated" "Ensure default IPv4 source route acceptance is disabled" check_sysctl_persistent net.ipv4.conf.default.accept_source_route 0
check "3.3.1.18" "L1" "Automated" "Ensure TCP SYN cookies are enabled" check_sysctl_persistent net.ipv4.tcp_syncookies 1
check "3.3.2.1" "L1" "Automated" "Ensure IPv6 forwarding is disabled" check_sysctl_persistent net.ipv6.conf.all.forwarding 0
check "3.3.2.3" "L1" "Automated" "Ensure IPv6 accept redirects are disabled" check_sysctl_persistent net.ipv6.conf.all.accept_redirects 0

# 4 - Host based firewall
check "4.1.1" "L1" "Automated" "Ensure firewalld is installed" has_pkg firewalld
check "4.1.2" "L1" "Automated" "Ensure firewalld backend is nftables" \
  bash -c 'grep -Psiq "^[[:space:]]*FirewallBackend[[:space:]]*=[[:space:]]*nftables\\b" /etc/firewalld/firewalld.conf && echo "FirewallBackend=nftables"'
check "4.1.3" "L1" "Automated" "Ensure firewalld service is enabled" service_enabled firewalld
check "4.1.3a" "L1" "Automated" "Ensure firewalld service is active" service_active firewalld
manual "4.1.4" "L1" "Ensure firewalld active zone target is configured" "Review firewall-cmd --get-active-zones and firewall-cmd --zone=<zone> --list-all; validate target and interfaces against approved network policy."
manual "4.1.5" "L1" "Ensure firewalld loopback traffic is configured" "Review permanent and runtime loopback rules for IPv4 and IPv6 using firewall-cmd; confirm spoofed loopback sources are dropped."
manual "4.1.6" "L1" "Ensure firewalld loopback source address traffic is configured" "Review firewalld loopback source/destination rules against the benchmark audit procedure."
manual "4.1.7" "L1" "Ensure firewalld services and ports are configured" "Compare all enabled services/ports in every active zone with the server's approved service inventory."

# 5 - SSH / privilege / authentication
check "5.1.2" "L1" "Automated" "Ensure SSH daemon does not permit empty passwords" sshd_value permitemptypasswords no
check "5.1.3" "L1" "Automated" "Ensure SSH root login is disabled" sshd_value permitrootlogin no
check "5.1.4" "L1" "Automated" "Ensure SSH maximum authentication attempts is limited" \
  bash -c 'v=$(sshd -T 2>/dev/null | awk "$1==\"maxauthtries\"{print \$2;exit}"); [[ "$v" =~ ^[0-9]+$ ]] && ((v<=4)) && echo "maxauthtries=$v"'
check "5.1.5" "L1" "Automated" "Ensure SSH X11 forwarding is disabled" sshd_value x11forwarding no
check "5.1.6" "L1" "Automated" "Ensure SSH IgnoreRhosts is enabled" sshd_value ignorerhosts yes
check "5.1.7" "L1" "Automated" "Ensure SSH HostbasedAuthentication is disabled" sshd_value hostbasedauthentication no
check "5.1.8" "L1" "Automated" "Ensure SSH GSSAPIAuthentication is disabled" sshd_value gssapiauthentication no
check "5.1.9" "L1" "Automated" "Ensure SSH UsePAM is enabled" sshd_value usepam yes
check "5.1.10" "L1" "Automated" "Ensure SSH DisableForwarding is enabled" sshd_value disableforwarding yes
check "5.2.1" "L1" "Automated" "Ensure sudo is installed" has_pkg sudo
check "5.2.2" "L1" "Automated" "Ensure sudo commands use pty" \
  bash -c 'grep -RhsE "^[[:space:]]*Defaults[[:space:]]+([^#]*,)?use_pty" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -q . && echo "use_pty configured"'
check "5.2.3" "L1" "Automated" "Ensure sudo log file is configured" \
  bash -c 'grep -RhsE "^[[:space:]]*Defaults[[:space:]]+([^#]*,)?logfile=" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -q . && echo "sudo logfile configured"'
check "5.2.4" "L1" "Automated" "Ensure users must provide password for privilege escalation" \
  bash -c '! grep -RhsE "^[[:space:]]*[^#].*NOPASSWD:" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -q . && echo "No active NOPASSWD rule found (review exceptions)"'
check "5.3.3.2.2" "L1" "Automated" "Ensure password minimum length is configured (minlen >= 14)" \
  bash -c 'v=$(grep -RhsE "^[[:space:]]*minlen[[:space:]]*=" /etc/security/pwquality.conf /etc/security/pwquality.conf.d 2>/dev/null | tail -1 | awk -F= "{gsub(/[[:space:]]/,\"\",\$2);print \$2}"); [[ "$v" =~ ^[0-9]+$ ]] && ((v>=14)) && echo "minlen=$v"'
check "5.3.3.2.3" "L1" "Automated" "Ensure password complexity credits are configured" \
  bash -c 'grep -RhsE "^[[:space:]]*(dcredit|ucredit|lcredit|ocredit)[[:space:]]*=[[:space:]]*-1" /etc/security/pwquality.conf /etc/security/pwquality.conf.d 2>/dev/null | wc -l | awk "{if (\$1>=4) {print \"Four complexity credits configured\"; exit 0} else {print \"Only \" \$1 \" complexity credits configured\"; exit 1}}"'
check "5.3.3.3.1" "L1" "Automated" "Ensure password history is configured (remember >= 5)" \
  bash -c 'v=$(grep -RhsE "^[[:space:]]*remember[[:space:]]*=" /etc/security/pwhistory.conf /etc/security/pwhistory.conf.d 2>/dev/null | tail -1 | awk -F= "{gsub(/[[:space:]]/,\"\",\$2);print \$2}"); [[ "$v" =~ ^[0-9]+$ ]] && ((v>=5)) && echo "remember=$v"'
check "5.3.3.1.1" "L1" "Automated" "Ensure password failed-attempt lockout is configured" \
  bash -c 'grep -RqsE "^[[:space:]]*deny[[:space:]]*=[[:space:]]*[1-5]([[:space:]]|$)" /etc/security/faillock.conf /etc/security/faillock.conf.d 2>/dev/null && echo "faillock deny configured (1-5)"'
check "5.3.3.1.2" "L1" "Automated" "Ensure password unlock time is configured" \
  bash -c 'grep -RqsE "^[[:space:]]*unlock_time[[:space:]]*=[[:space:]]*[1-9][0-9]*" /etc/security/faillock.conf /etc/security/faillock.conf.d 2>/dev/null && echo "faillock unlock_time configured"'
manual "5.3.2.1" "L1" "Ensure active authselect profile includes required PAM modules" "Run authselect current and authselect check; verify profile includes pam_faillock, pam_pwquality and pam_pwhistory as required by the benchmark."
manual "5.3.2.2" "L1" "Ensure pam_faillock module is enabled" "Review authselect profile and effective PAM stack; ensure preauth/authfail/account integration is correct."
manual "5.3.2.3" "L1" "Ensure pam_pwquality module is enabled" "Review effective system-auth/password-auth PAM stack and authselect profile."
manual "5.3.2.4" "L1" "Ensure pam_pwhistory module is enabled" "Review effective system-auth/password-auth PAM stack and authselect profile."

# 6 - Logging and auditing
check "6.1.1" "L1" "Automated" "Ensure auditd is installed" has_pkg audit
check "6.1.2" "L1" "Automated" "Ensure auditd service is enabled" service_enabled auditd
check "6.1.3" "L1" "Automated" "Ensure auditd service is active" service_active auditd
check "6.1.4" "L1" "Automated" "Ensure audit configuration is immutable" \
  bash -c 'auditctl -s 2>/dev/null | awk "$1==\"enabled\" && $2==2 {ok=1} END {if(ok) {print \"audit enabled=2 (immutable)\"; exit 0} else {print \"audit immutable flag not set\"; exit 1}}"'
check "6.2.1" "L1" "Automated" "Ensure rsyslog is installed" has_pkg rsyslog
check "6.2.2" "L1" "Automated" "Ensure rsyslog is enabled" service_enabled rsyslog
check "6.2.3" "L1" "Automated" "Ensure rsyslog is active" service_active rsyslog
manual "6.3.3.*" "L1/L2" "Ensure required audit rules are configured" "Review /etc/audit/rules.d/*.rules and auditctl -l against every applicable CIS audit-rule recommendation, including identity, privileged commands, network changes, time changes, file deletion, DAC, MAC and kernel module events."
manual "6.3.3.22" "L2" "Ensure running and on-disk audit configuration is the same" "Run augenrules --check; compare merged rules and auditctl -l. This is a manual CIS recommendation."
manual "6.3.4.*" "L1" "Ensure audit log and audit configuration file permissions are configured" "Review ownership and permissions of /var/log/audit, audit logs, /etc/audit, rules and audit tools against each individual CIS recommendation."

# 7 - System maintenance / file permissions / accounts
check "7.1.1" "L1" "Automated" "Ensure permissions on /etc/passwd are configured" \
  bash -c '[[ $(stat -Lc "%a:%U:%G" /etc/passwd) == "644:root:root" ]] && echo "/etc/passwd mode/owner/group correct"'
check "7.1.2" "L1" "Automated" "Ensure permissions on /etc/passwd- are configured" \
  bash -c '[[ ! -e /etc/passwd- ]] || [[ $(stat -Lc "%a:%U:%G" /etc/passwd-) == "600:root:root" ]] && echo "/etc/passwd- absent or 600:root:root"'
check "7.1.3" "L1" "Automated" "Ensure permissions on /etc/group are configured" \
  bash -c '[[ $(stat -Lc "%a:%U:%G" /etc/group) == "644:root:root" ]] && echo "/etc/group mode/owner/group correct"'
check "7.1.4" "L1" "Automated" "Ensure permissions on /etc/shadow are configured" \
  bash -c 'p=$(stat -Lc "%a:%U" /etc/shadow); [[ "$p" == "0:root" || "$p" == "400:root" || "$p" == "600:root" ]] && echo "/etc/shadow mode/owner=$p"'
check "7.1.5" "L1" "Automated" "Ensure permissions on /etc/gshadow are configured" \
  bash -c 'p=$(stat -Lc "%a:%U" /etc/gshadow); [[ "$p" == "0:root" || "$p" == "400:root" || "$p" == "600:root" ]] && echo "/etc/gshadow mode/owner=$p"'
check "7.2.1" "L1" "Automated" "Ensure accounts in /etc/passwd use shadowed passwords" \
  bash -c 'awk -F: "$2==\"\" {print; bad=1} END {if(!bad) print \"No empty password fields in /etc/passwd\"; exit bad}" /etc/passwd'
check "7.2.2" "L1" "Automated" "Ensure no duplicate UIDs exist" \
  bash -c 'awk -F: "{c[\$3]++} END {for (u in c) if(c[u]>1) {print \"Duplicate UID: \" u; bad=1} if(!bad) print \"No duplicate UIDs\"; exit bad}" /etc/passwd'
check "7.2.3" "L1" "Automated" "Ensure no duplicate GIDs exist" \
  bash -c 'awk -F: "{c[\$3]++} END {for (g in c) if(c[g]>1) {print \"Duplicate GID: \" g; bad=1} if(!bad) print \"No duplicate GIDs\"; exit bad}" /etc/group'
check "7.2.4" "L1" "Automated" "Ensure no duplicate user names exist" \
  bash -c 'awk -F: "{c[\$1]++} END {for (u in c) if(c[u]>1) {print \"Duplicate user: \" u; bad=1} if(!bad) print \"No duplicate usernames\"; exit bad}" /etc/passwd'
check "7.2.5" "L1" "Automated" "Ensure no duplicate group names exist" \
  bash -c 'awk -F: "{c[\$1]++} END {for (g in c) if(c[g]>1) {print \"Duplicate group: \" g; bad=1} if(!bad) print \"No duplicate group names\"; exit bad}" /etc/group'
check "7.2.6" "L1" "Automated" "Ensure root is the only UID 0 account" \
  bash -c 'awk -F: "$3==0 && $1!=\"root\" {print \"Unexpected UID 0 account: \" $1; bad=1} END {if(!bad) print \"root is the only UID 0 account\"; exit bad}" /etc/passwd'
check "7.2.7" "L1" "Automated" "Ensure root PATH integrity (basic check)" \
  bash -c 'case ":$PATH:" in *::*) echo "Empty PATH component"; exit 1;; esac; [[ ":$PATH:" != *":.:"* ]] && echo "No current-directory PATH component"'

# Explicitly manual controls: avoid false PASS from incomplete environment-dependent logic.
manual "1.1.*" "L1" "Ensure filesystem partitions and mount options meet CIS requirements" "Validate all required mount points and options (/tmp, /var, /var/tmp, /var/log, /var/log/audit, /home, /dev/shm) using findmnt and /etc/fstab. Account for approved systemd mount-unit configurations."
manual "1.2.*" "L1" "Ensure package repositories and GPG keys are configured" "Review enabled repositories, repository GPG checks, installed package signatures and organization-approved patching sources."
manual "1.4.*" "L1" "Ensure bootloader configuration permissions and authentication" "Review grub configuration ownership/mode, bootloader password and kernel command-line protections."
manual "2.*" "L1" "Review all unnecessary services and client packages" "Compare installed packages, enabled services, listening sockets and business requirements with the applicable CIS recommendations."
manual "5.1.1" "L1" "Ensure SSH crypto policy is not overridden" "Review /etc/ssh/sshd_config, Include files, /etc/sysconfig/sshd and system crypto policy. Validate effective ciphers, MACs and KEX algorithms against CIS and site policy."
manual "5.1.*" "L1" "Review remaining SSH daemon recommendations" "Validate effective sshd -T output, SSH host key permissions, access controls, banner content, login grace time, client alive settings and algorithm lists against each benchmark item."
manual "5.2.*" "L1" "Review sudo and su access controls" "Validate sudoers syntax, included files, timestamp timeout, re-authentication, su group restriction and exception rules."
manual "5.3.*" "L1" "Review PAM, password aging and account lockout controls" "Validate authselect integrity, effective PAM stack, password aging in /etc/login.defs and per-account chage values, root lockout applicability and password quality."
manual "6.*" "L1/L2" "Review complete logging and auditing configuration" "Validate all audit rules, audit log retention/space actions, journald/rsyslog forwarding, log file permissions, time synchronization logging and remote log protection."
manual "7.1.*" "L1" "Review all critical file and directory permissions" "Run the benchmark's file permission audit procedures for all listed files and directories; inspect world-writable directories, unowned files and unauthorized SUID/SGID files."
manual "7.2.*" "L1" "Review local account and password status" "Review inactive accounts, password expiration, system accounts, home directories, dot files, shell assignment and local group membership against each CIS recommendation."
manual "L2.*" "L2" "Review remaining Level 2 Server recommendations" "This script includes selected Level 2 checks only. Assess every additional Level 2 Server recommendation in the supplied CIS Benchmark manually or with a validated assessor."

PCT=0
DEN=$((PASS_COUNT + FAIL_COUNT))
if (( DEN > 0 )); then PCT=$((PASS_COUNT * 100 / DEN)); fi
{
  echo
  echo "================ SUMMARY ================"
  echo "Total findings : $TOTAL"
  echo "PASS           : $PASS_COUNT"
  echo "FAIL           : $FAIL_COUNT"
  echo "MANUAL         : $MANUAL_COUNT"
  echo "N/A            : $NA_COUNT"
  echo "Automated pass rate (PASS/(PASS+FAIL)): ${PCT}%"
  echo
  echo "IMPORTANT:"
  echo "- This is an audit-only starter script, not a CIS-CAT replacement or a complete CIS assessment."
  echo "- Only checks explicitly implemented above are automated."
  echo "- MANUAL items must be assessed before claiming CIS compliance."
  echo "- Verify recommendation IDs, profile applicability and expected values against your licensed/current benchmark copy."
  echo "- Do not treat the automated pass rate as the overall CIS compliance score."
  echo "CSV: $CSV"
} | tee -a "$REPORT"

echo
echo "Audit completed. Results saved in: $OUTDIR"
echo "Text report: $REPORT"
echo "CSV report : $CSV"
