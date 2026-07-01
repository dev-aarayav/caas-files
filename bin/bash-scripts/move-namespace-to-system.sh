#!/bin/bash

set -euo pipefail

echo "Retrieving System project ID from kube-system namespace..."

SYSTEM_PROJECT_ID=$(kubectl get ns kube-system -o jsonpath='{.metadata.annotations.field\.cattle\.io/projectId}')

if [[ -z "$SYSTEM_PROJECT_ID" ]]; then
  echo "ERROR: Could not retrieve System project ID"
  exit 1
fi

echo "Found System project ID: $SYSTEM_PROJECT_ID"

# Check if namespace exists
if kubectl get ns caas-traefik >/dev/null 2>&1; then
  echo "Namespace 'caas-traefik' exists"

  EXISTING_ANNOTATION=$(kubectl get ns caas-traefik -o jsonpath='{.metadata.annotations.field\.cattle\.io/projectId}')

  if [[ -n "$EXISTING_ANNOTATION" ]]; then
    echo "Namespace already has project annotation: $EXISTING_ANNOTATION"
  else
    echo "Adding System project annotation to 'caas-traefik' namespace..."

    kubectl annotate ns caas-traefik field.cattle.io/projectId="$SYSTEM_PROJECT_ID" --overwrite

    echo "Successfully annotated 'caas-traefik' with project ID: $SYSTEM_PROJECT_ID"
  fi
else
  echo "Namespace 'caas-traefik' does not exist, skipping"
fi
