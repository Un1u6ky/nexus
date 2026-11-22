//! The TXT entries and addresses of an mDNS `_nexus._tcp` record: anyone on the LAN can announce one.
#![no_main]

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use arbitrary::Arbitrary;
use libfuzzer_sys::fuzz_target;

#[derive(Arbitrary, Debug)]
struct Record {
    instance: String,
    port: u16,
    v4: Vec<[u8; 4]>,
    v6: Vec<[u8; 16]>,
    txt: Vec<(String, String)>,
}

fuzz_target!(|record: Record| {
    let mut addresses: Vec<IpAddr> = record.v4.iter().map(|b| IpAddr::V4(Ipv4Addr::from(*b))).collect();
    addresses.extend(record.v6.iter().map(|b| IpAddr::V6(Ipv6Addr::from(*b))));
    let pairs: Vec<(&str, &str)> = record.txt.iter().map(|(key, value)| (key.as_str(), value.as_str())).collect();
    let host = format!("{}.local.", record.instance);
    let Ok(info) = mdns_sd::ServiceInfo::new("_nexus._tcp.local.", &record.instance, &host, &addresses[..], record.port, &pairs[..]) else {
        return;
    };
    nexus_discovery::fuzz::service(&info);
});
