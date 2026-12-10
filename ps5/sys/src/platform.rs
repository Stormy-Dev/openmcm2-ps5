//! What the C shell provides on the console (shell/main.c), with stand-ins on the host so the rest
//! of the crate builds and tests on a Mac.
// SPDX-License-Identifier: GPL-3.0-or-later

#[cfg(target_vendor = "sie")]
mod imp {
    use std::ffi::{c_char, c_int, c_uint, c_void, CString};

    extern "C" {
        fn ps5_notify(msg: *const c_char);
        fn ps5_log(msg: *const c_char);
        fn ps5_sysinfo(buf: *mut c_char, len: usize);
        fn ps5_heapinfo(buf: *mut c_char, len: usize);
        fn ps5_crash_set_step(step: *const c_char);
        fn ps5_crash_set_udp(fd: c_int, addr: *const c_void, len: c_uint);
    }

    fn c(s: &str) -> CString {
        CString::new(s.replace('\0', " ")).unwrap_or_default()
    }
    fn buffer(f: unsafe extern "C" fn(*mut c_char, usize)) -> String {
        let mut buf = vec![0u8; 512];
        unsafe { f(buf.as_mut_ptr().cast(), buf.len()) };
        let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
        String::from_utf8_lossy(&buf[..end]).into_owned()
    }

    pub fn log_line(s: &str) {
        unsafe { ps5_log(c(s).as_ptr()) }
    }
    pub fn notify(s: &str) {
        unsafe { ps5_notify(c(s).as_ptr()) }
    }
    pub fn sysinfo() -> String {
        buffer(ps5_sysinfo)
    }
    pub fn heapinfo() -> String {
        buffer(ps5_heapinfo)
    }
    pub fn crash_step(s: &str) {
        unsafe { ps5_crash_set_step(c(s).as_ptr()) }
    }
    /// Hands the crash handler the log socket and the Mac's address (IPv4).
    pub fn crash_udp(sock: &std::net::UdpSocket, dest: std::net::SocketAddrV4) {
        use std::os::fd::AsRawFd;
        // struct sockaddr_in as FreeBSD lays it out: len, family, port (BE), addr (BE), zero[8].
        let mut sa = [0u8; 16];
        sa[0] = 16;
        sa[1] = 2; // AF_INET
        sa[2..4].copy_from_slice(&dest.port().to_be_bytes());
        sa[4..8].copy_from_slice(&dest.ip().octets());
        unsafe { ps5_crash_set_udp(sock.as_raw_fd(), sa.as_ptr().cast(), sa.len() as c_uint) }
    }
}

#[cfg(not(target_vendor = "sie"))]
mod imp {
    pub fn log_line(s: &str) {
        eprintln!("{s}");
    }
    pub fn notify(s: &str) {
        eprintln!("[toast] {s}");
    }
    pub fn sysinfo() -> String {
        "host (no console)".into()
    }
    pub fn heapinfo() -> String {
        "host (no platform heap)".into()
    }
    pub fn crash_step(_s: &str) {}
    pub fn crash_udp(_sock: &std::net::UdpSocket, _dest: std::net::SocketAddrV4) {}
}

pub use imp::*;
