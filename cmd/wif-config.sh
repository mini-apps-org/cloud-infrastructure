#!/bin/bash
# Single source of truth for the GitHub Actions OIDC provider
# (github-pool/github-provider), used by auth and recommendations. Sourced by
# setup-cd-access.sh, whose `providers update-oidc` REPLACES the condition and
# the mapping. league has its own pool in terraform/league/ci.tf.

export GITHUB_ORG="mini-apps-org"
export POOL_ID="github-pool"
export PROVIDER_ID="github-provider"

# Repositories allowed to exchange a token at all. Who may impersonate WHICH
# service account is decided by the per-SA bindings, not here.
export WIF_ATTRIBUTE_CONDITION="assertion.repository in ['${GITHUB_ORG}/auth-service', '${GITHUB_ORG}/recommendations-be', '${GITHUB_ORG}/league-be', '${GITHUB_ORG}/cloud-infrastructure']"

# attribute.repo_ref exists for the deployer binding: it lets IAM require
# repository AND branch together (cloud-infrastructure@refs/heads/master).
# Binding on attribute.ref alone would also admit league-be's master.
export WIF_ATTRIBUTE_MAPPING="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repo_ref=assertion.repository+'@'+assertion.ref"
