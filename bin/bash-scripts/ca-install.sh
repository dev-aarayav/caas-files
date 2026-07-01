#!/usr/bin/env bash
#
# Based on:
#   https://certificates.intel.com/Trust
#   https://www.bounca.org/tutorials/install_root_certificate.html#linux-ubuntu-debian

set -e
source /etc/os-release

case $NAME in
Ubuntu)
    certs_folder='/usr/local/share/ca-certificates'
    cmd='/usr/sbin/update-ca-certificates'
    ;;
SLES)
    certs_folder='/etc/pki/trust/anchors'
    cmd='/usr/sbin/update-ca-certificates'
    ;;
Fedora)
    certs_folder='/etc/pki/ca-trust/source/anchors'
    cmd='/bin/update-ca-trust'
    ;;
"CentOS Stream")
    certs_folder='/etc/pki/ca-trust/source/anchors'
    cmd='/bin/update-ca-trust extract'
    ;;
"Rocky Linux")
    certs_folder='/etc/pki/ca-trust/source/anchors'
    cmd='/bin/update-ca-trust extract'
    ;;
"Red Hat Enterprise Linux")
    certs_folder='/etc/pki/ca-trust/source/anchors'
    cmd='/bin/update-ca-trust'
    ;;
*)
    echo "Error: unsupported OS $NAME"
    exit 1
    ;;
esac

downloadCerts(){
  if ! [ -x "$(command -v unzip)" ]; then
    echo 'Error: unzip is not installed.' >&2
    exit 1
  fi
  for certs_file in "IntelSHA256TrustChain-Base64.zip" "IntelSHA384TrustChain-Base64.zip" "IntelSHA512TrustChain-Base64.zip"; do
    certs_url="http://certificates.intel.com/repository/certificates/TrustBundles/$certs_file"
    wget --no-proxy $certs_url -O $certs_folder/$certs_file
    unzip -u $certs_folder/$certs_file -d $certs_folder
    rm $certs_folder/$certs_file
  done
}

installCerts(){
  chmod 644 $certs_folder/*.crt
  eval "$cmd"
}

downloadCerts
installCerts

echo ""
echo "=================================================="
echo " IMPORTANT:"
echo " Docker service MUST be restarted for Docker to "
echo " read and apply the new CAs."
echo " e.g.: 'service docker restart'"
echo "=================================================="
echo ""
