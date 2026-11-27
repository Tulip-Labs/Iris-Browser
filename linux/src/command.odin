// The commands of the chat: what the user can type, as one table. The chips
// above the input, the hints and the parser (command_parse) all read it, so
// a new command is one entry here and a handler.
package iris

Command_Id :: enum u8 { None, Open, Search, Search_Youtube, Agent }

Command_Def :: struct {
	id:   Command_Id,
	name: string, // "/search"
	hint: string, // what it does, in a few words
	icon: Icon,
}

@(rodata) COMMANDS := [?]Command_Def{
	{.Search, "/search", "Search the web", .Search},
	{.Search_Youtube, "/searchyoutube", "Search YouTube", .Play},
	{.Open, "/open", "Open a website", .Globe},
	{.Agent, "/agent", "Ask the assistant", .Sparkle},
}
