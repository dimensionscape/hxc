// A class of the host's that no test exposes to the script
class HostHidden
{
	public var word:String = "secret";
	public function new() {}
	public function tell():String return word;
}
