#!/usr/bin/env bash
# Creates the S3 bucket for the Terraform state. Run once; safe to run again.
# Terraform cannot create the bucket that stores its own state.
set -euo pipefail

if (($# != 2)); then
  echo "Usage: ${0##*/} <bucket name> <region>" >&2
  exit 1
fi
bucket=$1
region=$2

if ! aws s3api head-bucket --bucket "$bucket" &>/dev/null; then
  location=()
  # us-east-1 is the default and is rejected when passed explicitly.
  if [[ "$region" != us-east-1 ]]; then
    location=(--create-bucket-configuration "LocationConstraint=$region")
  fi
  aws s3api create-bucket --bucket "$bucket" --region "$region" "${location[@]}" >/dev/null
fi

# Versioning makes it possible to recover an older state.
aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
echo "State bucket $bucket is ready (S3 encrypts it by default)"
