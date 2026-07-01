#!/bin/bash
set -euo pipefail

# Purpose: Install and initialize the CIFS FlexVolume plugin for Kubernetes

echo "[INFO] Starting CIFS FlexVolume plugin configuration..."

plugin_dir="/var/lib/kubelet/volumeplugins/fstab~cifs"
plugin_file="${plugin_dir}/cifs"
plugin_url="https://raw.githubusercontent.com/fstab/cifs/master/cifs"

# Ensure plugin directory exists
mkdir -p "${plugin_dir}"

# Download plugin if not present
if [[ ! -f "${plugin_file}" ]]; then
    echo "[INFO] Downloading CIFS plugin..."
    curl -fsSL -o "${plugin_file}" "${plugin_url}" || {
        echo "[ERROR] Failed to download CIFS plugin from ${plugin_url}"
        exit 1
    }
    chmod 755 "${plugin_file}"
    echo "[INFO] CIFS plugin installed at ${plugin_file}"
else
    echo "[INFO] CIFS plugin already present at ${plugin_file}"
fi

# Initialize the plugin and verify success
if "${plugin_file}" init 2>&1 | grep -iq "success"; then
    echo "[INFO] CIFS plugin initialized successfully."
else
    echo "[ERROR] CIFS plugin initialization failed!"
    exit 1
fi

