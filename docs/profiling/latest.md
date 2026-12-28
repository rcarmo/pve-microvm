# Latest pre-release profiling

Workload: open and lay out the Create µVM dialog, submit valid values to the
mock Proxmox API, then lay out and close the command handoff. Compare v0.4.8
and v0.4.9 with 35 cycles per pass, five warm-up cycles, and three runs per
build in alternating order.

Tool: Chromium 161 DevTools CPU sampling (1 ms) and JavaScript allocation
sampling (8 KiB), in separate passes. The fixture used Proxmox's packaged
Ext JS 7.0.0-9 and the widget toolkit's HTML-encoding setting. No live
Proxmox host was involved.

| Median per 35 cycles | v0.4.8 | v0.4.9 |
| --- | ---: | ---: |
| CPU sample time, excluding idle | 800 ms | 885 ms |
| Sampled JS allocations | 52.5 MB | 53.4 MB |

Style lookup, focus and framework layout dominate the CPU samples. The
read-only text area adds about 2.4 ms per open-and-submit cycle in this
fixture. Sampled allocations rose by about 2%. The simpler static banner
and plain command value avoid escaping rendered markup. These samples do
not measure server or guest performance. Raw captures were not retained.
