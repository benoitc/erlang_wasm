Compare the merged main (24b49d5) to preparation at load and publication
on first use. Six pairs per ordering and a base/base null on a Mac mini
with the five-minute load average below eight at both ends of each pair.
Time 2,000 requests after 300 warm-ups, taking their within-launch median.
The core fixtures have 25 and 200 defined functions. Each request creates
a process, instantiates, calls and destroys. Also exercise the 25- and
128-function Rust cores through wasm_tools 0.3.0's normal request API.

For the warm core requests, require median change/base at most 0.85 in
both orderings. For the real component calls require at most 1.03. Check
base/base in [0.95, 1.05] for those four comparisons before accepting.
Record median cold load, first request, cache stats and actual change in
node-wide persistent-term allocation. Reject a design that costs more
in cold load plus first request than it saves over the next ten requests,
or more than triples retained persistent-term bytes after use. Prefer a
single budgeted cache entry if both alternatives meet those bounds.
