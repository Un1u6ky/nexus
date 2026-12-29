use super::{fail, guard, ok, uuid_from, uuid_of, NexusCore, NexusError, NexusResult, NexusUuid};

fn bad_argument() -> NexusResult {
    fail(NexusError::InvalidArgument(
        "invalid direct argument".into(),
    ))
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NexusQuality {
    pub route: i32,
    pub direct: i32,
    pub lan: i32,
    pub bluetooth: i32,
    pub online: i32,
    pub session: i32,
    pub rtt_ms: i32,
    pub resumes: i32,
    pub resume_failures: i32,
}

impl From<nexus_core::ConnectionQuality> for NexusQuality {
    fn from(value: nexus_core::ConnectionQuality) -> Self {
        Self {
            route: value.route,
            direct: value.direct as i32,
            lan: value.lan as i32,
            bluetooth: value.bluetooth as i32,
            online: value.online as i32,
            session: value.session as i32,
            rtt_ms: value.rtt_ms,
            resumes: value.resumes.min(i32::MAX as u32) as i32,
            resume_failures: value.resume_failures.min(i32::MAX as u32) as i32,
        }
    }
}

/// # Safety
/// Core, UUID and output pointers follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_quality(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    out_quality: *mut NexusQuality,
) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || out_quality.is_null() {
            return bad_argument();
        }
        *out_quality = (*core).node.quality(uuid_from(&*peer)).into();
        ok()
    })
}

/// # Safety
/// Core, UUID and output pointers follow the crate rules. Blocks while connecting and pinging;
/// call it off the UI thread.
#[no_mangle]
pub unsafe extern "C" fn nexus_quality_measure(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    out_quality: *mut NexusQuality,
) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || out_quality.is_null() {
            return bad_argument();
        }
        match (*core).node.measure_quality(uuid_from(&*peer)) {
            Ok(quality) => {
                *out_quality = quality.into();
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// Core and UUID pointers follow the crate rules. out_packet has room for 17 bytes.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_begin(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    role: i32,
    out_attempt: *mut NexusUuid,
    out_packet: *mut u8,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || peer.is_null()
            || out_attempt.is_null()
            || out_packet.is_null()
            || !matches!(role, 0..=2)
        {
            return bad_argument();
        }
        let node = &(*core).node;
        let peer = uuid_from(&*peer);
        let result = if role == 2 {
            node.direct_begin_saved_client(peer)
        } else {
            node.direct_begin(peer, role == 1)
        };
        match result {
            Ok((id, packet)) => {
                *out_attempt = uuid_of(id);
                out_packet.copy_from_nonoverlapping(packet.as_ptr(), packet.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// Core, UUID and input follow the crate rules. out_packet has room for 17 bytes.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_step(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    input: *const u8,
    len: usize,
    out_packet: *mut u8,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || attempt.is_null()
            || input.is_null()
            || len > 512
            || out_packet.is_null()
        {
            return bad_argument();
        }
        match (*core)
            .node
            .direct_step(uuid_from(&*attempt), std::slice::from_raw_parts(input, len))
        {
            Ok(packet) => {
                out_packet.copy_from_nonoverlapping(packet.as_ptr(), packet.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// Core and UUID follow the crate rules. Each output has room for 33 bytes.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_credentials(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    out_ssid: *mut u8,
    out_password: *mut u8,
) -> NexusResult {
    guard(|| {
        if core.is_null() || attempt.is_null() || out_ssid.is_null() || out_password.is_null() {
            return bad_argument();
        }
        out_ssid.write_bytes(0, 33);
        out_password.write_bytes(0, 33);
        match (*core).node.direct_credentials(uuid_from(&*attempt)) {
            Ok((ssid, password)) if ssid.len() <= 32 && password.len() <= 32 => {
                out_ssid.copy_from_nonoverlapping(ssid.as_ptr(), ssid.len());
                out_password.copy_from_nonoverlapping(password.as_ptr(), password.len());
                ok()
            }
            Ok(_) => bad_argument(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// Core and UUID pointers follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_cancel(core: *mut NexusCore, attempt: *const NexusUuid) {
    guard(|| {
        if let (Some(core), Some(attempt)) = (core.as_ref(), attempt.as_ref()) {
            core.node.direct_cancel(uuid_from(attempt));
        }
    })
}

/// # Safety
/// `seen` must be writable and `core` live. A nil UUID means no work.
#[no_mangle]
pub unsafe extern "C" fn nexus_presence_refresh_candidate(core: *mut NexusCore, seen: *mut NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || seen.is_null() {
            return bad_argument();
        }
        *seen = uuid_of((*core).node.presence_refresh_candidate().unwrap_or_default());
        ok()
    })
}

/// # Safety
/// The UUIDs and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_pair_begin(
    core: *mut NexusCore,
    seen: *const NexusUuid,
    outgoing: i32,
    attempt: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null() || seen.is_null() || attempt.is_null() || !matches!(outgoing, 0..=3) {
            return bad_argument();
        }
        let node = &(*core).node;
        let result = if outgoing >= 2 {
            node.direct_refresh_begin(uuid_from(&*seen), outgoing == 3)
        } else {
            node.direct_pair_begin(uuid_from(&*seen), outgoing == 1)
        };
        match result {
            Ok(id) => {
                *attempt = uuid_of(id);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// input has len bytes or is null with len zero. output holds 128 bytes.
/// count and peer must be writable, separate from the buffers.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_pair_io(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    input: *const u8,
    len: usize,
    output: *mut u8,
    count: *mut usize,
    peer: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || attempt.is_null()
            || (len != 0 && input.is_null())
            || len > 128
            || output.is_null()
            || count.is_null()
            || peer.is_null()
        {
            return bad_argument();
        }
        let input = if len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(input, len)
        };
        let mut packet = [0; 128];
        match (*core)
            .node
            .direct_pair_io(uuid_from(&*attempt), input, &mut packet)
        {
            Ok((n, done)) => {
                output.copy_from_nonoverlapping(packet.as_ptr(), n);
                *count = n;
                *peer = uuid_of(done.unwrap_or_default());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// As nexus_direct_pair_io, with an explicit output capacity of 1..512 bytes.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_pair_io_limited(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    input: *const u8,
    len: usize,
    output: *mut u8,
    output_len: usize,
    count: *mut usize,
    peer: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || attempt.is_null()
            || (len != 0 && input.is_null())
            || len > 512
            || output.is_null()
            || output_len == 0
            || output_len > 512
            || count.is_null()
            || peer.is_null()
        {
            return bad_argument();
        }
        let input = if len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(input, len)
        };
        let output = std::slice::from_raw_parts_mut(output, output_len);
        match (*core)
            .node
            .direct_pair_io(uuid_from(&*attempt), input, output)
        {
            Ok((n, done)) => {
                *count = n;
                *peer = uuid_of(done.unwrap_or_default());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// IP addresses contain four bytes each in network order. peer must be writable.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_open(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    local: *const [u8; 4],
    host: *const [u8; 4],
    peer: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || attempt.is_null()
            || local.is_null()
            || host.is_null()
            || peer.is_null()
        {
            return bad_argument();
        }
        match (*core)
            .node
            .direct_open(uuid_from(&*attempt), (*local).into(), (*host).into())
        {
            Ok(id) => {
                *peer = uuid_of(id);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// Same buffers as nexus_direct_open, plus a live Android Network handle.
#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_open_network(
    core: *mut NexusCore,
    attempt: *const NexusUuid,
    local: *const [u8; 4],
    host: *const [u8; 4],
    network: u64,
    peer: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null()
            || attempt.is_null()
            || local.is_null()
            || host.is_null()
            || network == 0
            || peer.is_null()
        {
            return bad_argument();
        }
        match (*core).node.direct_open_network(
            uuid_from(&*attempt),
            (*local).into(),
            (*host).into(),
            network,
        ) {
            Ok(id) => {
                *peer = uuid_of(id);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
/// The UUID and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_plan(core: *mut NexusCore, peer: *const NexusUuid) -> i32 {
    guard(|| match (core.as_ref(), peer.as_ref()) {
        (Some(core), Some(peer)) => core.node.direct_plan(uuid_from(peer)),
        _ => 0,
    })
}

/// # Safety
/// The UUID and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_plan_wifi(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    can_host: i32,
    prefer_join: i32,
    requested: i32,
) -> i32 {
    guard(|| match (core.as_ref(), peer.as_ref()) {
        (Some(core), Some(peer)) => core.node.direct_plan_wifi(
            uuid_from(peer),
            can_host != 0,
            prefer_join != 0,
            requested != 0,
        ),
        _ => 0,
    })
}

/// # Safety
/// The UUID and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_poll(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    busy: i32,
) -> i32 {
    guard(|| match (core.as_ref(), peer.as_ref()) {
        (Some(core), Some(peer)) => i32::from(core.node.direct_poll(uuid_from(peer), busy != 0)),
        _ => 0,
    })
}

/// # Safety
/// The UUID and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_active(core: *mut NexusCore, peer: *const NexusUuid) -> i32 {
    guard(|| match (core.as_ref(), peer.as_ref()) {
        (Some(core), Some(peer)) => i32::from(core.node.direct_active(uuid_from(peer))),
        _ => 0,
    })
}

/// # Safety
/// The UUID and core follow the crate rules.
#[no_mangle]
pub unsafe extern "C" fn nexus_direct_close(core: *mut NexusCore, peer: *const NexusUuid) {
    guard(|| {
        if let (Some(core), Some(peer)) = (core.as_ref(), peer.as_ref()) {
            core.node.direct_close(uuid_from(peer));
        }
    })
}
