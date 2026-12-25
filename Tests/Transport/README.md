# Drive HTTP loopback tests

Run `Tests/Transport/check.sh` from the FylSync source directory or invoke the script by absolute path. It compiles the production DriveHTTP and Endpoint sources with Apple Swift, then uses Apple’s /usr/bin/python3 and the Python standard library to create two temporary HTTP servers on ephemeral 127.0.0.1 ports. Python stops the servers when the child exits. The shell trap removes the temporary build directory.

Tests use a fixed synthetic authorization string, a fake resource key, and generated binary data. No OAuth, keychain or cloud client code is linked. The server checks the exact request body and computes its own SHA-256 using hashlib. Swift checks the returned digest with CryptoKit. Probes cover GET, POST, conditional PUT, a dropped upload acknowledgment, fixed-size and streaming limits, compressed-body expansion, truncation, malformed HTTP and JSON, error statuses, timeout, cancellation and redirects. A request reaching the redirect destination fails the suite even if the client removed its authorization header.

These are local transport checks. They do not validate TLS, Google API authorization, real Drive quota behavior or synchronization against an actual account. The short timeout test sets URLRequest.timeoutInterval on a deliberately delayed loopback request. It does not wait through the production 30-minute resource timeout.
