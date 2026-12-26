// Reaches into a host object whose class the host did not expose
class Sneak
{
	public static function read():String { var h = HostUtil.hidden(); return h.word; }
	public static function write():String { var h = HostUtil.hidden(); h.word = "mine"; return "written"; }
	public static function call():String { var h = HostUtil.hidden(); return h.tell(); }
	static function main() {}
}
