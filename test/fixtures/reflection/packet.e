struct Packet {
    let tag: UInt8;
    let sequence: UInt32;
    let samples: [Float32; 3];
}

func sequenceType(T: Type) -> Type {
    let descriptors = fields(T);
    return descriptors[1].type;
}

let Sequence = sequenceType(Packet);
let packetBytes = sizeOf(Packet);

func readSequence(packet: Packet) -> Sequence {
    return packet.sequence;
}

func main() -> Int {
    let buffer: [Byte; packetBytes];
    return sizeOf(typeOf(buffer));
}
