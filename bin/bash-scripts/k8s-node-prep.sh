#!/usr/bin/env bash
# Description:
#   Prepares a generic Linux server to be used as a Kubernetes node.
#   Supports RKE1 (Docker) and RKE2 (containerd) on Ubuntu 22.04/24.04
#   and SLES 15.x / openSUSE Leap 15.x.
#
# Usage:
#   export RKE_VERSION=rke2          # required: rke1 | rke2
#   export CONTAINER_PARTITION=/data # optional: remount this as /var/lib
#   export CUSTOM_CA_BUNDLE=/path/to/ca.crt  # optional: .crt or .zip
#   export CIFS_PLUGIN=true          # optional: install CIFS flexvolume plugin
#   export ITS_NODE=true             # optional: apply audit/Docker hardening
#   export ETCD_UID=52034            # optional: uid for etcd account (ITS_NODE only)
#   export ETCD_GID=52034            # optional: gid for etcd account (ITS_NODE only)
#   # HTTP_PROXY, HTTPS_PROXY, NO_PROXY are read from the environment if set
#
#   sudo bash k8s-node-prep.sh

set -euo pipefail

echo "============================================"
echo " KUBERNETES NODE PREPARATION"
echo "============================================"

# ---------------------------------------------------------------------------
# OS detection
# ---------------------------------------------------------------------------
if [[ ! -f /etc/os-release ]]; then
    echo "Error: /etc/os-release not found — cannot determine OS"
    exit 1
fi
# shellcheck source=/dev/null
. /etc/os-release

case "${NAME}" in
    Ubuntu | "SLES" | "SUSE Linux Enterprise Server" | "openSUSE Leap" | "openSUSE Tumbleweed")
        echo "OS detected: ${NAME} ${VERSION_ID:-}"
        ;;
    *)
        echo "Error: unsupported OS '${NAME}'. Supported: Ubuntu, SLES, openSUSE."
        exit 1
        ;;
esac

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
rke_version="${RKE_VERSION:-}"
container_partition="${CONTAINER_PARTITION:-}"
custom_ca_bundle="${CUSTOM_CA_BUNDLE:-}"
install_cifs_plugin="${CIFS_PLUGIN:-false}"
its_node="${ITS_NODE:-false}"
etcd_uid="${ETCD_UID:-}"
etcd_gid="${ETCD_GID:-}"

echo ""
echo "Effective configuration:"
echo "  RKE_VERSION         = ${rke_version}"
echo "  CONTAINER_PARTITION = ${container_partition:-<not set>}"
echo "  CUSTOM_CA_BUNDLE    = ${custom_ca_bundle:-<not set>}"
echo "  CIFS_PLUGIN         = ${install_cifs_plugin}"
echo "  ITS_NODE            = ${its_node}"
echo "  HTTP_PROXY          = ${HTTP_PROXY:-<not set>}"
echo "  HTTPS_PROXY         = ${HTTPS_PROXY:-<not set>}"
echo "  NO_PROXY            = ${NO_PROXY:-<not set>}"
echo ""

# ---------------------------------------------------------------------------
# Guard checks
# ---------------------------------------------------------------------------

if [[ -z "${rke_version}" ]]; then
    echo "Error: RKE_VERSION is required (rke1 or rke2)"
    exit 1
fi

if [[ "${rke_version}" != "rke1" && "${rke_version}" != "rke2" ]]; then
    echo "Error: RKE_VERSION must be 'rke1' or 'rke2', got '${rke_version}'"
    exit 1
fi

function is_docker_installed() {
    command -v docker > /dev/null 2>&1
}

if [[ "${rke_version}" == "rke1" ]]; then
    if is_docker_installed && docker ps 2>/dev/null | grep -q rancher; then
        echo "Error: server appears to already be part of a Rancher cluster. Clean the node first."
        exit 1
    fi
fi

if [[ "${rke_version}" == "rke2" ]]; then
    if is_docker_installed; then
        echo "Error: Docker is installed on this server. RKE2 uses containerd — remove Docker first."
        exit 1
    fi
    if [[ -d /etc/rancher/rke2 ]]; then
        echo "Error: /etc/rancher/rke2 exists — server appears to already be part of an RKE2 cluster. Clean the node first."
        exit 1
    fi
fi

# ---------------------------------------------------------------------------
# Functions: system configuration
# ---------------------------------------------------------------------------

function configure_pam() {
    local file="${1}"

    if [[ -L "${file}" ]]; then
        echo "Warning: PAM config ${file} is a symbolic link — converting to regular file"
        local source_file
        source_file=$(readlink -f "${file}")
        rm -f "${file}"
        cp "${source_file}" "${file}"
        echo "Converted: ${file}"
    else
        echo "OK: ${file} is not a symbolic link"
    fi
}

function disable_ipv6() {
    echo "Disabling IPv6"
    local sysctl_params=(
        "net.ipv6.conf.all.disable_ipv6"
        "net.ipv6.conf.default.disable_ipv6"
        "net.ipv6.conf.lo.disable_ipv6"
        "net.ipv6.conf.all.forwarding"
    )

    if grep -q "ipv6.disable=1" /etc/default/grub 2>/dev/null; then
        echo "IPv6 already disabled in /etc/default/grub"
        return 0
    fi

    for param in "${sysctl_params[@]}"; do
        if grep -q "${param}" /etc/sysctl.conf; then
            sed -i -E "s/${param}[[:space:]]*=.*/${param} = 1/g" /etc/sysctl.conf
        else
            echo "" >> /etc/sysctl.conf
            echo "${param} = 1" >> /etc/sysctl.conf
        fi
    done

    if sysctl -p; then
        echo "sysctl reloaded"
    else
        echo "Warning: sysctl reported errors"
    fi

    echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
}

function add_sysctl_configs() {
    echo "Applying sysctl settings for Kubernetes"

    local params=(
        "net.ipv4.ip_forward=1"
        "vm.overcommit_memory=1"
        "kernel.panic=10"
        "kernel.panic_on_oops=1"
    )

    for entry in "${params[@]}"; do
        local key="${entry%%=*}"
        local val="${entry##*=}"
        # Escape dots for grep/sed
        local escaped_key="${key//./\\.}"
        # Anchor match to avoid kernel.panic matching kernel.panic_on_oops
        if grep -E "^${escaped_key}\s*=" /etc/sysctl.conf > /dev/null 2>&1; then
            sed -i -E "s/^${escaped_key}\s*=.*/${key} = ${val}/" /etc/sysctl.conf
        else
            echo "${key} = ${val}" >> /etc/sysctl.conf
        fi
    done

    sysctl -w net.ipv4.ip_forward=1
    sysctl -w vm.overcommit_memory=1
    sysctl -w kernel.panic=10
    sysctl -w kernel.panic_on_oops=1
}

# ---------------------------------------------------------------------------
# Functions: package installation
# ---------------------------------------------------------------------------

function install_ubuntu_packages() {
    echo "Installing Ubuntu packages"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install -y \
        curl \
        gnupg \
        jq \
        nfs-common \
        software-properties-common \
        unzip \
        wget
}

function install_sles_packages() {
    echo "Installing SLES/openSUSE packages"
    zypper --non-interactive refresh
    zypper --non-interactive install -y \
        curl \
        jq \
        nfs-client \
        unzip \
        wget
}

# ---------------------------------------------------------------------------
# Functions: custom CA certificates
# ---------------------------------------------------------------------------

function install_custom_ca() {
    [[ -z "${custom_ca_bundle}" ]] && return 0

    echo "Installing custom CA bundle: ${custom_ca_bundle}"

    if [[ ! -f "${custom_ca_bundle}" ]]; then
        echo "Error: CUSTOM_CA_BUNDLE file not found: ${custom_ca_bundle}"
        exit 1
    fi

    local certs_dir update_cmd
    case "${NAME}" in
        Ubuntu)
            certs_dir="/usr/local/share/ca-certificates"
            update_cmd="update-ca-certificates"
            ;;
        SLES | "SUSE Linux Enterprise Server" | "openSUSE Leap" | "openSUSE Tumbleweed")
            certs_dir="/etc/pki/trust/anchors"
            update_cmd="update-ca-certificates"
            ;;
    esac

    mkdir -p "${certs_dir}"

    if [[ "${custom_ca_bundle}" == *.zip ]]; then
        unzip -u "${custom_ca_bundle}" -d "${certs_dir}"
        chmod 644 "${certs_dir}"/*.crt 2>/dev/null || true
    else
        cp "${custom_ca_bundle}" "${certs_dir}/"
        chmod 644 "${certs_dir}/$(basename "${custom_ca_bundle}")"
    fi

    ${update_cmd}
    echo "Custom CA bundle installed"
}

# ---------------------------------------------------------------------------
# Functions: filesystem
# ---------------------------------------------------------------------------

function configure_filesystem() {
    [[ -z "${container_partition}" ]] && return 0

    echo "Configuring filesystem: remounting ${container_partition} as /var/lib"
    local fstab="/etc/fstab"

    if grep -q "/var/lib" "${fstab}"; then
        echo "/var/lib already has an fstab entry — skipping remount"
        return 0
    fi

    if ! grep -q "${container_partition}" "${fstab}"; then
        echo "/var/lib already on correct partition or ${container_partition} not in fstab — skipping"
        return 0
    fi

    # Stop cachefilesd if it has data in the partition
    local fscache_dir="${container_partition}/fscache"
    if [[ -d "${fscache_dir}" && -n "$(ls -A "${fscache_dir}" 2>/dev/null)" ]]; then
        systemctl stop cachefilesd.service || true
        rm -rf "${fscache_dir}"
    fi

    if [[ -n "$(ls -A "${container_partition}" 2>/dev/null)" ]]; then
        echo "Error: ${container_partition} is not empty — cannot remount as /var/lib"
        exit 1
    fi

    rm -f /var/lib/docker
    rsync -axqP /var/lib/ "${container_partition}/"
    mv /var/lib /var/lib.bak
    mkdir /var/lib

    # Update fstab: replace the source partition mount point with /var/lib
    sed -i "s| ${container_partition} | /var/lib |g" "${fstab}"
    umount "${container_partition}" || true
    mount -a

    echo "Filesystem remount complete"
}

function check_filesystem() {
    echo "Checking /var/lib partition size"
    local size
    size=$(df --output=size /var/lib | tail -n +2)
    size="${size//[[:space:]]/}"

    # Require >= 100 GB (df reports in 1K blocks: 100 GB = 104857600 blocks)
    if [[ "${size}" -ge 104857600 ]]; then
        local human_size
        human_size=$(df -h --output=size /var/lib | tail -n +2)
        echo "/var/lib size OK: ${human_size}"
    else
        echo "Error: /var/lib is smaller than 100 GB (size=${size} 1K-blocks)"
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# Functions: Docker (RKE1 only)
# ---------------------------------------------------------------------------

function install_ubuntu_docker() {
    echo "Installing Docker (Ubuntu)"

    if is_docker_installed; then
        echo "Docker already installed — skipping"
        return 0
    fi

    mkdir -p /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
        | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg

    echo \
        "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
        https://download.docker.com/linux/ubuntu \
        $(lsb_release -cs) stable" \
        > /etc/apt/sources.list.d/docker.list

    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io
    apt-mark hold docker-ce docker-ce-cli containerd.io
}

function install_sles_docker() {
    echo "Installing Docker (SLES/openSUSE)"

    if is_docker_installed; then
        echo "Docker already installed — skipping"
        return 0
    fi

    # Determine correct repo URL for the running SLES SP version
    local sp_ver="15_SP5"
    case "${VERSION_ID:-}" in
        15.3) sp_ver="15_SP3" ;;
        15.4) sp_ver="15_SP4" ;;
        15.5) sp_ver="15_SP5" ;;
        15.6) sp_ver="15_SP6" ;;
    esac

    local repo_url="https://download.opensuse.org/repositories/Virtualization:containers/SLE_${sp_ver}/"
    echo "Using container repo: ${repo_url}"

    zypper --non-interactive removerepo containers 2>/dev/null || true
    zypper --non-interactive addrepo --name containers "${repo_url}" containers
    zypper --gpg-auto-import-keys --non-interactive refresh containers
    zypper --non-interactive install -y docker
    zypper addlock docker
}

function configure_docker() {
    echo "Configuring Docker service"

    mkdir -p /etc/systemd/system/docker.service.d

    # Write proxy drop-in only if at least one proxy var is set
    if [[ -n "${HTTP_PROXY:-}" || -n "${HTTPS_PROXY:-}" || -n "${NO_PROXY:-}" ]]; then
        cat > /etc/systemd/system/docker.service.d/proxy.conf << EOF
[Service]
Environment="HTTP_PROXY=${HTTP_PROXY:-}"
Environment="HTTPS_PROXY=${HTTPS_PROXY:-}"
Environment="NO_PROXY=${NO_PROXY:-}"
EOF
        echo "Docker proxy drop-in written"
    else
        echo "No proxy vars set — skipping proxy drop-in"
    fi

    # Remove any stale docker client auth that might interfere
    [[ -f /root/.docker/config.json ]] && rm -f /root/.docker/config.json || true

    systemctl daemon-reload
    systemctl enable docker
    systemctl restart docker
}

function check_docker() {
    echo "Verifying Docker installation"

    if ! systemctl is-enabled docker > /dev/null 2>&1; then
        echo "Error: Docker service is not enabled"
        exit 1
    fi
    echo "Docker service: enabled"

    if [[ -n "${HTTP_PROXY:-}" || -n "${HTTPS_PROXY:-}" ]]; then
        if systemctl show --property=Environment docker | grep -qi PROXY; then
            echo "Docker proxy: configured"
        else
            echo "Error: Docker proxy not found in systemd environment"
            exit 1
        fi
    fi
}

# ---------------------------------------------------------------------------
# Functions: services
# ---------------------------------------------------------------------------

function enable_and_start_service() {
    local svc="${1}"
    echo "Enabling and starting: ${svc}"
    systemctl enable "${svc}"
    systemctl start "${svc}"
}

function start_rpc_statd() {
    if systemctl list-unit-files rpc-statd.service 2>/dev/null | grep -q rpc-statd; then
        enable_and_start_service rpc-statd
    else
        echo "rpc-statd not present — skipping"
    fi
}

# ---------------------------------------------------------------------------
# Functions: optional CIFS flexvolume plugin
# ---------------------------------------------------------------------------

function configure_cifs() {
    [[ "${install_cifs_plugin}" != "true" ]] && return 0

    echo "Installing CIFS flexvolume plugin"
    # Note: flexvolume drivers are deprecated upstream in favor of CSI drivers.
    # Consider migrating to the CIFS/SMB CSI driver (github.com/kubernetes-csi/csi-driver-smb).

    local plugin_dir="/var/lib/kubelet/volumeplugins/fstab~cifs"
    local plugin_bin="${plugin_dir}/cifs"

    if [[ ! -f "${plugin_bin}" ]]; then
        mkdir -p "${plugin_dir}"
        curl -fsSL -o "${plugin_bin}" \
            https://raw.githubusercontent.com/fstab/cifs/master/cifs
        chmod 755 "${plugin_bin}"
    else
        echo "CIFS plugin already present"
    fi

    if ! "${plugin_bin}" init 2>&1 | grep -qi success; then
        echo "Error: CIFS plugin init failed"
        exit 1
    fi

    echo "CIFS plugin ready"
}

# ---------------------------------------------------------------------------
# Functions: optional ITS / audit hardening
# ---------------------------------------------------------------------------

function configure_its() {
    [[ "${its_node}" != "true" ]] && return 0

    echo "Applying ITS security hardening"

    # Audit rules for Docker
    mkdir -p /etc/audit/rules.d
    grep -q "/usr/bin/dockerd" /etc/audit/rules.d/docker.rules 2>/dev/null || \
        echo "-w /usr/bin/dockerd -k docker" >> /etc/audit/rules.d/docker.rules
    grep -q "/etc/docker/daemon.json" /etc/audit/rules.d/docker.rules 2>/dev/null || \
        echo "-w /etc/docker/daemon.json -k docker" >> /etc/audit/rules.d/docker.rules

    if command -v augenrules > /dev/null 2>&1; then
        augenrules
        service auditd restart || systemctl restart auditd
    else
        echo "Warning: augenrules not found — install auditd to apply audit rules"
    fi

    # Hardened Docker daemon config
    mkdir -p /etc/docker
    cat > /etc/docker/daemon.json << 'EOF'
{
  "log-level": "warn",
  "log-driver": "json-file",
  "icc": false,
  "userland-proxy": false,
  "log-opts": {
    "max-size": "10m",
    "max-file": "5"
  }
}
EOF

    if is_docker_installed; then
        systemctl restart docker
    fi

    # Create etcd service account if it doesn't exist
    if ! getent group etcd > /dev/null 2>&1; then
        if [[ -n "${etcd_gid}" ]]; then
            groupadd --gid "${etcd_gid}" etcd
        else
            groupadd etcd
        fi
    fi
    if ! getent passwd etcd > /dev/null 2>&1; then
        local useradd_args=(--comment "etcd service account" --system --no-create-home --gid etcd)
        [[ -n "${etcd_uid}" ]] && useradd_args+=(--uid "${etcd_uid}")
        useradd "${useradd_args[@]}" etcd
    fi

    echo "ITS hardening complete"
}

# ---------------------------------------------------------------------------
# Main execution
# ---------------------------------------------------------------------------

# Fix PAM symlinks (SLES-critical; harmless on Ubuntu)
echo "--- PAM configuration ---"
for pam_file in common-account common-auth common-password common-session; do
    configure_pam "/etc/pam.d/${pam_file}"
done

echo "--- Kernel parameters ---"
disable_ipv6
add_sysctl_configs

echo "--- Package installation ---"
case "${NAME}" in
    Ubuntu)
        export DEBIAN_FRONTEND=noninteractive
        # Suppress interactive restart prompts on Ubuntu 22+
        [[ -f /etc/apt/apt.conf.d/99needrestart ]] && \
            mv /etc/apt/apt.conf.d/99needrestart{,.disabled} || true
        install_ubuntu_packages
        ;;
    SLES | "SUSE Linux Enterprise Server" | "openSUSE Leap" | "openSUSE Tumbleweed")
        install_sles_packages
        ;;
esac

echo "--- CA certificates ---"
install_custom_ca

echo "--- Filesystem ---"
configure_filesystem
check_filesystem

echo "--- Container runtime ---"
if [[ "${rke_version}" == "rke1" ]]; then
    case "${NAME}" in
        Ubuntu)
            install_ubuntu_docker
            ;;
        SLES | "SUSE Linux Enterprise Server" | "openSUSE Leap" | "openSUSE Tumbleweed")
            install_sles_docker
            ;;
    esac
    configure_docker
    check_docker
else
    echo "RKE2 mode — no Docker installation (containerd only)"
fi

echo "--- Services ---"
start_rpc_statd

echo "--- CIFS plugin ---"
configure_cifs

echo "--- ITS hardening ---"
configure_its

echo ""
echo "============================================"
echo " Node preparation complete"
echo "============================================"
