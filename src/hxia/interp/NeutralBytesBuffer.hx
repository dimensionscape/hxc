package hxia.interp;

// std/haxe/io/BytesBuffer.hx as cpp has it: `b` is the array of bytes itself, which a cppia's inlined
// addByte pushes to. A host's own BytesBuffer keeps its bytes in another form.
class NeutralBytesBuffer {
	public var b:Array<Int> = [];
	public var length(get, never):Int;

	public function new() {}

	public function get_length():Int
		return b.length;

	public function addByte(byte:Int):Void
		b.push(byte & 255);

	public function add(src:NeutralBytes):Void
		addBytes(src, 0, src.length);

	public function addString(v:String, ?encoding:haxe.io.Encoding):Void
		add(NeutralBytes.fromHost(haxe.io.Bytes.ofString(v, encoding)));

	public function addInt32(v:Int):Void {
		addByte(v);
		addByte(v >> 8);
		addByte(v >> 16);
		addByte(v >>> 24);
	}

	public function addInt64(v:haxe.Int64):Void {
		addInt32(v.low);
		addInt32(v.high);
	}

	public function addFloat(v:Float):Void
		addInt32(haxe.io.FPHelper.floatToI32(v));

	public function addDouble(v:Float):Void
		addInt64(haxe.io.FPHelper.doubleToI64(v));

	public function addBytes(src:NeutralBytes, pos:Int, len:Int):Void {
		if (pos < 0 || len < 0 || pos + len > src.length)
			throw haxe.io.Error.OutsideBounds;
		for (i in pos...pos + len)
			b.push(src.get(i));
	}

	public function getBytes():NeutralBytes {
		var bytes = NeutralBytes.ofData(b);
		b = null;
		return bytes;
	}
}
