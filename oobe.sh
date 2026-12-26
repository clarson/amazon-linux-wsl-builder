#!/bin/bash

set -ueo pipefail

DEFAULT_GROUPS='adm'
DEFAULT_UID='1000'

export LANG=C.UTF-8
export LC_ALL=C.UTF-8

[ -x /usr/bin/mount ] || dnf install -y util-linux-core
if ! grep -qs ' /mnt/c ' /proc/mounts; then
  mkdir -p /mnt/c
  /usr/bin/mount -t drvfs 'C:' /mnt/c
fi

windows_powershell=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
if [ ! -x "$windows_powershell" ]; then
  echo "Cannot find Windows PowerShell at $windows_powershell; cannot detect the Windows user locale." >&2
  exit 1
fi
if ! windows_locale=$("$windows_powershell" -NoLogo -NoProfile -NonInteractive \
  -Command '[System.Globalization.CultureInfo]::CurrentCulture.Name' </dev/null | tr -d '\r'); then
  echo 'Could not read the Windows user locale.' >&2
  exit 1
fi

use_c_locale() {
  local answer
  while true; do
    read -r -p 'Use C.UTF-8 instead? [y/N] ' answer
    case "$answer" in
      y|Y) linux_locale=C.UTF-8; return ;;
      ''|n|N) echo 'Locale setup cancelled.' >&2; return 1 ;;
      *) echo 'Please enter y or n.' ;;
    esac
  done
}

if [[ "$windows_locale" =~ ^([a-z]{2,3})-([A-Z]{2})$ ]]; then
  language=${BASH_REMATCH[1]}
  linux_locale="${language}_${BASH_REMATCH[2]}.UTF-8"
  if ! language_package=$(dnf -q repoquery --available --queryformat '%{name}' "glibc-langpack-$language"); then
    echo "Could not query the language package for '$windows_locale'." >&2
    exit 1
  fi
  if [ -z "$language_package" ]; then
    echo "No Amazon Linux language package is available for '$windows_locale'." >&2
    use_c_locale
  else
    dnf install -y "glibc-langpack-$language"
    if ! locale -a | grep -Fxi "${linux_locale//.UTF-8/.utf8}" > /dev/null; then
      echo "Windows locale '$windows_locale' is not available as $linux_locale on Amazon Linux." >&2
      use_c_locale
    fi
  fi
else
  echo "Cannot automatically map Windows locale '$windows_locale' to a Linux locale." >&2
  use_c_locale
fi
printf 'LANG=%s\n' "$linux_locale" > /etc/locale.conf

[ -x /usr/sbin/adduser ] || dnf install -y shadow-utils || exit 1
[ -x /usr/sbin/sudo ] || dnf install -y sudo || exit 1

if getent passwd "$DEFAULT_UID" > /dev/null ; then
  echo 'User account already exists, skipping creation'
  exit 0
fi

if [ ! -x /usr/sbin/adduser ]
then
    echo 'Cannot create users with out adduser command'
    exit 0
fi

echo 'Please create a default UNIX user account. The username does not need to match your Windows username.'
echo 'For more information visit: https://aka.ms/wslusers'

while true
do
  if ! read -r -p 'Enter new UNIX username: ' username; then
    echo 'No username provided; setup cancelled.' >&2
    exit 1
  fi
  if [ -z "$username" ]; then
    echo 'Username cannot be empty.'
    continue
  fi

  if /usr/sbin/adduser --uid "$DEFAULT_UID" "$username"
  then

    if /usr/sbin/usermod "$username" -aG "$DEFAULT_GROUPS"
    then
      break
    fi
    
    /usr/sbin/deluser "$username"
  fi
done

cat << EOF >> /etc/wsl.conf

[user]
default=$username

EOF

while true; do
  read -p 'Automount the host file system on startup? [Y/n] ' autoyes
  case "$autoyes" in
    ''|y|Y)
      sed -i -z -e "s/\[automount\]\nenabled=false\n/[automount]\n/" \
        -e "s/\[interop\]\nappendWindowsPath=false\n//" /etc/wsl.conf
      break
      ;;
    n|N)
      sed -i -e '/^\[automount\]$/a enabled=false' /etc/wsl.conf
      break
      ;;
    *) echo 'Please enter y or n.' ;;
  esac
done
echo Must hard restart wsl distro for locale and automount changes to take effect
echo Run: wsl.exe --terminate "$WSL_DISTRO_NAME"
echo Run: wsl.exe -d "$WSL_DISTRO_NAME"

[ ! -f /root/.bash_profile ] || rm /root/.bash_profile
