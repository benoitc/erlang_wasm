# Guest block crossing

Compare 6021c70 with the change in separate emulators. The input is a
synthetic kernel and replaceable block sharing a memory and table. Use
six pairs per ordering and run a baseline/baseline null first. Require
five-minute load below 8 at each end. For the primary warm round trip,
require a median change/base ratio at most 0.95 at both compile qualities
in each ordering. Require no slowdown above 1.03 on background compile
time and peak RSS. Report first entry and validation as observations.
Count table resolutions and actual entries separately from timing.
Guest wall-clock improvements require independent Mac mini measurements.
