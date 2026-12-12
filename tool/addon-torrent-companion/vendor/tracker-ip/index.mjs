// bittorrent-tracker's UDP parser only uses this operation. The value is the
// 32-bit IPv4 field already decoded from the packet by Node's Buffer.
function toString(address) {
  if (!Number.isInteger(address) || address < 0 || address > 0xffffffff) {
    throw new TypeError('Expected an unsigned 32-bit IPv4 address.');
  }
  const octets = [address >>> 24, (address >>> 16) & 255, (address >>> 8) & 255, address & 255];
  return octets.join('.');
}

export default { toString };
