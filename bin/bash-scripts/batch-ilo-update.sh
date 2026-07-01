#!/bin/bash

# ============================================
#  AWX Batch Job Launcher for ILO Certificates
# ============================================
# This script triggers an AWX job template for multiple ILOs sequentially.
# It reads credentials from environment variables and a list of FQDNs from a file.
#
# Required ENV vars:
#   ILO_USERNAME, ILO_PASSWORD, TOKEN
#
# Usage:
#   export ILO_USERNAME="sys_account"
#   export ILO_PASSWORD="sys_account_psswd"
#   export TOKEN="venfai-token"
#   ./batch_ilo_update.sh
# ============================================

# --- User Configuration ---
JOB_TEMPLATE="Update iLO Certificate"
ILO_FILE="${1:-ilo_list.txt}"   # File with one FQDN per line
LOG_FILE="awx_ilo_trigger.log"  # Log output file
DELAY=180                       # Delay between triggers (seconds)
# ---------------------------

# --- Validate environment ---
if [[ -z "$ILO_USERNAME" || -z "$ILO_PASSWORD" || -z "$TOKEN" ]]; then
  echo "❌ Missing required environment variables (ILO_USERNAME, ILO_PASSWORD, TOKEN)."
  echo "   Please export them before running this script."
  exit 1
fi

# --- Validate ILO list file ---
if [[ ! -f "$ILO_FILE" ]]; then
  echo "❌ File '$ILO_FILE' not found. Please create it with one ILO FQDN per line."
  exit 1
fi

# --- Prompt for user inputs ---
read -p "Enter ILO version (e.g., 4 or 5): " ILO_VERSION
read -p "Force certificate update? (true/false): " FORCE_CERT_UPDATE
echo ""

# --- Load ILO FQDNs from file ---
mapfile -t ILO_LIST < "$ILO_FILE"
ILO_COUNT=${#ILO_LIST[@]}

echo "============================================"
echo " Launching AWX Jobs for ILO Certificate Update"
echo "============================================"
echo "Total ILOs: $ILO_COUNT"
echo "Delay between jobs: $DELAY seconds"
echo "Log file: $LOG_FILE"
echo ""

# --- Start processing ---
for ILO_FQDN in "${ILO_LIST[@]}"; do
  echo "[$(date '+%F %T')] Launching job for: $ILO_FQDN" | tee -a "$LOG_FILE"
  
  awx job_templates launch "$JOB_TEMPLATE" \
    --job_type=run \
    --extra_vars="{
      \"ilofqdn\": \"$ILO_FQDN\",
      \"ilousername\": \"$ILO_USERNAME\",
      \"ilopassword\": \"$ILO_PASSWORD\",
      \"token\": \"$TOKEN\",
      \"ilo_version\": \"$ILO_VERSION\",
      \"force_cert_update\": \"$FORCE_CERT_UPDATE\"
    }" \
    -f human | tee -a "$LOG_FILE"

  echo "[$(date '+%F %T')] Job for $ILO_FQDN triggered. Waiting $DELAY seconds..." | tee -a "$LOG_FILE"
  echo "" | tee -a "$LOG_FILE"

  sleep "$DELAY"
done

echo "============================================"
echo "✅ All ILO jobs triggered successfully!"
echo "Log saved to: $LOG_FILE"
echo "============================================"

