# Security

torlanes runs local proxies. If you find a vulnerability (for example something that exposes the pool to the network, or a privilege issue in the installer or gateway), please report it privately through GitHub's "Report a vulnerability" button on the Security tab rather than a public issue.

By default everything binds to 127.0.0.1. Binding elsewhere (`GW_BIND`, `LB_BIND`) creates an open proxy unless you firewall it.
