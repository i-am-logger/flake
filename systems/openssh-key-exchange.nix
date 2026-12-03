# sshd offers the post-quantum key exchanges first and the classic curve25519 ones after them,
# so no client is refused while each device (the Mac, the phone apps) is proven
# post-quantum-capable. The classic names go in a later switch, after the last device is proven.
{
  network.openssh.keyExchangeAlgorithms = [
    "mlkem768x25519-sha256"
    "sntrup761x25519-sha512"
    "sntrup761x25519-sha512@openssh.com"
    "curve25519-sha256"
    "curve25519-sha256@libssh.org"
  ];
}
