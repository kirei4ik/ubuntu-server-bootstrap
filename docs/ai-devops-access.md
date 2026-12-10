# AI DevOps access — implementation phase 1

Issue #3. Draft, not deployable. This phase implements the identity validation and key rendering foundation only. No account or SSH configuration is changed. Default disabled.

Each identity contains name, public_key (Ed25519), allowed_ips (explicit IPv4/IPv6 CIDRs). Keep real inventory local. The renderer rejects empty lists, invalid CIDRs, unrestricted /0, duplicate keys and invalid key blobs. Output must eventually be installed in a root-owned AuthorizedKeysFile with a separate ForceCommand policy. Do not install the output alone as a complete access solution.

Run: python3 -m unittest discover -s tests -p test_ai_devops_identities.py

Remaining: integrate with existing AllowUsers/AllowGroups and bootstrap lifecycle; implement dispatcher, account lifecycle, external audit, rollback and VM tests. No production rollout before review and explicit approval.
