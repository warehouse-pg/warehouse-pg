-- Reject a bytea too short to contain the fixed AOCSVPInfo header.
SELECT aocsvpinfo_decode(decode('00000000', 'hex'), 0, 0);

-- Reproducer: the unvalidated entry count indexes far beyond the bytea.
SELECT aocsvpinfo_decode(decode('00000000ffffff7f', 'hex'), 2147483646, 0);

-- Reject a declared entry count that cannot fit in this bytea.
SELECT aocsvpinfo_decode(decode('00000000ffffff7f00000000', 'hex'), 2147483646, 0);
