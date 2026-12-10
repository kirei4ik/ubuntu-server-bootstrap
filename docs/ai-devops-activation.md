# Activation design — not yet deployable

The candidate Match User policy and effective-settings checker are review artifacts, not installed by the staging playbook.

Before activation:
1. Confirm independent administrator login and provider console, snapshot all touched files and account state.
2. Reject existing unmanaged ai-devops accounts and conflicting bootstrap_users/common.users entries. Ensure no sudo grants, privileged primary/supplementary groups or writable command paths.
3. Integrate with existing AllowUsers/AllowGroups without removing administrator entries. Check Match precedence, Include ordering and Ubuntu OpenSSH support. Validate candidate with sshd -t and sshd -T -C for agent and administrator, including IPv6. Some directives may be unsupported inside Match on target versions; fail closed and redesign if so.
4. Install root-owned dispatcher and key file; keep key file empty until policy is validated and SSH reload succeeds. Use a dedicated root-owned login shell or otherwise prove shell startup cannot execute user-controlled files.
5. Verify independent admin login and positive/negative agent connections from actual source IPs before accepting deployment. On failure revoke keys, terminate agent sessions, restore previous configuration and reload after validation.
6. Implement revocation independently of password lock. Test repeat bootstrap, alternate authentication, SSH forwarding, SFTP, shell escape and external logging.

Do not deploy the candidate template manually. Activation remains blocked until integration and VM tests are complete.
