// A class of the host that is made with any number of names
class HostMany
{
	public var names:String;

	public function new(...names:String)
	{
		this.names = names.length + names.toArray().join("+");
	}
}
