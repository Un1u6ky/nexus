import Foundation

@_silgen_name("nexus_pointer_step")
func nexus_pointer_step(
    _ remote: Int32,
    _ x: Int32,
    _ y: Int32,
    _ dx: Int32,
    _ dy: Int32,
    _ localWidth: Int32,
    _ localHeight: Int32,
    _ remoteWidth: Int32,
    _ remoteHeight: Int32,
    _ homeRight: Int32,
    _ outKind: UnsafeMutablePointer<Int32>,
    _ outRemote: UnsafeMutablePointer<Int32>,
    _ outX: UnsafeMutablePointer<Int32>,
    _ outY: UnsafeMutablePointer<Int32>
) -> Int32

@_silgen_name("nexus_pointer_encode")
func nexus_pointer_encode(
    _ kind: Int32,
    _ id: UnsafePointer<UInt8>,
    _ x: Int32,
    _ y: Int32,
    _ width: Int32,
    _ height: Int32,
    _ button: UInt8,
    _ down: Int32,
    _ scroll: Int32,
    _ out: UnsafeMutablePointer<UInt8>
) -> Int32

@_silgen_name("nexus_pointer_decode")
func nexus_pointer_decode(
    _ bytes: UnsafePointer<UInt8>,
    _ length: Int,
    _ outKind: UnsafeMutablePointer<Int32>,
    _ outId: UnsafeMutablePointer<UInt8>,
    _ outX: UnsafeMutablePointer<Int32>,
    _ outY: UnsafeMutablePointer<Int32>,
    _ outWidth: UnsafeMutablePointer<Int32>,
    _ outHeight: UnsafeMutablePointer<Int32>,
    _ outButton: UnsafeMutablePointer<UInt8>,
    _ outDown: UnsafeMutablePointer<Int32>,
    _ outScroll: UnsafeMutablePointer<Int32>
) -> Int32

func pointerInt(_ value: Int) -> Int32 {
    Int32(clamping: value)
}
