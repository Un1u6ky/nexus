//! Byte tunnel. The relay only splices two TCP sockets.
//! NXS1 and TLS run inside that socket, so the relay cannot read the file.

use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use uuid::Uuid;

const MAGIC: &[u8; 4] = b"NXRL";
const VERSION: u8 = 1;
const REGISTER: u8 = 1;
const DIAL: u8 = 2;

pub async fn listen(addr: SocketAddr, stop: Arc<AtomicBool>) -> Result<(), String> {
    let listener = TcpListener::bind(addr).await.map_err(|e| e.to_string())?;
    listen_on(listener, stop).await
}

pub async fn listen_on(listener: TcpListener, stop: Arc<AtomicBool>) -> Result<(), String> {
    let waiting = std::sync::Arc::new(tokio::sync::Mutex::new(std::collections::HashMap::<Uuid, std::collections::VecDeque<TcpStream>>::new()));
    loop {
        if stop.load(Ordering::Relaxed) {
            return Ok(());
        }
        let accepted = tokio::select! {
            _ = tokio::time::sleep(Duration::from_millis(200)) => None,
            result = listener.accept() => Some(result),
        };
        let Some(accepted) = accepted else { continue };
        let (socket, _) = accepted.map_err(|e| e.to_string())?;
        let waiting = std::sync::Arc::clone(&waiting);
        tokio::spawn(async move {
            if let Err(err) = handle(socket, waiting).await {
                let _ = err;
            }
        });
    }
}

async fn handle(
    mut socket: TcpStream,
    waiting: std::sync::Arc<tokio::sync::Mutex<std::collections::HashMap<Uuid, std::collections::VecDeque<TcpStream>>>>,
) -> Result<(), String> {
    let (op, id) = read_header(&mut socket).await?;
    match op {
        REGISTER => {
            socket.write_all(&[0]).await.map_err(|e| e.to_string())?;
            waiting.lock().await.entry(id).or_default().push_back(socket);
            Ok(())
        }
        DIAL => {
            let peer = waiting.lock().await.get_mut(&id).and_then(|queue| queue.pop_front());
            if let Some(peer) = peer {
                socket.write_all(&[0]).await.map_err(|e| e.to_string())?;
                splice(socket, peer).await;
                Ok(())
            } else {
                let _ = socket.write_all(&[1]).await;
                Err("device is not registered".into())
            }
        }
        _ => Err("unknown relay op".into()),
    }
}

pub async fn register(relay: SocketAddr, id: Uuid) -> Result<TcpStream, String> {
    let mut stream = TcpStream::connect(relay).await.map_err(|e| e.to_string())?;
    write_header(&mut stream, REGISTER, id).await?;
    expect_ready(&mut stream).await?;
    Ok(stream)
}

pub async fn dial(relay: SocketAddr, id: Uuid) -> Result<TcpStream, String> {
    let mut last = String::from("device is not registered");
    for _ in 0..20 {
        let mut stream = TcpStream::connect(relay).await.map_err(|e| e.to_string())?;
        write_header(&mut stream, DIAL, id).await?;
        match expect_ready(&mut stream).await {
            Ok(()) => return Ok(stream),
            Err(err) => {
                last = err;
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
        }
    }
    Err(last)
}

async fn splice(left: TcpStream, right: TcpStream) {
    let (mut left_read, mut left_write) = left.into_split();
    let (mut right_read, mut right_write) = right.into_split();
    let forward = tokio::io::copy(&mut left_read, &mut right_write);
    let backward = tokio::io::copy(&mut right_read, &mut left_write);
    let _ = tokio::join!(forward, backward);
}

async fn write_header(stream: &mut TcpStream, op: u8, id: Uuid) -> Result<(), String> {
    let mut bytes = Vec::with_capacity(22);
    bytes.extend_from_slice(MAGIC);
    bytes.push(VERSION);
    bytes.push(op);
    bytes.extend_from_slice(id.as_bytes());
    stream.write_all(&bytes).await.map_err(|e| e.to_string())
}

async fn read_header(stream: &mut TcpStream) -> Result<(u8, Uuid), String> {
    let mut bytes = [0u8; 22];
    stream.read_exact(&mut bytes).await.map_err(|e| e.to_string())?;
    if &bytes[0..4] != MAGIC || bytes[4] != VERSION {
        return Err("bad relay header".into());
    }
    let id = Uuid::from_bytes(bytes[6..22].try_into().unwrap());
    Ok((bytes[5], id))
}

async fn expect_ready(stream: &mut TcpStream) -> Result<(), String> {
    let mut status = [0u8; 1];
    stream.read_exact(&mut status).await.map_err(|e| e.to_string())?;
    if status[0] == 0 {
        Ok(())
    } else {
        Err("device is not registered".into())
    }
}
