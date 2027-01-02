# Changelog

What each build of the app changes for its user. `make tag` wants a section for the build it tags at
the top. The GitHub release and the update window show every section since the last published build.

## 0.10-151

- **Change a running agent's tools:** the edit dialog of an agent lists its built-in tools, MCP servers and skills to tick, each server whole or tool by tool. A change applies when the agent's turn ends and keeps the conversation. Removed tools still use context until the next compaction. Needs rafiki v0.10.4.
- **The rafiki servers of a claude agent** can be changed in the same dialog. The agent restarts to apply them.

## 0.10-146

- **Keys for the library on the Mac:** Option-Command-3 to Option-Command-7 open Tasks, Memory, Memory approvals, Presets and Secrets. In the agent list, `s` opens the secrets and `p` the presets, as in the cockpit.
- **Coming back from another window** puts the cursor where it was, in the message box or the agent list.
- **`x` twice** in the agent list stops or closes the selected agent, whether or not it has subagents. The cockpit does the same.
- **Every tool in a preset:** the tools of a preset are chosen from all the built-in tools of the server, each with a line on what it does, and no longer only from the names other presets use. Needs rafiki with API level 10.
- **Close protection** works with rafiki at API level 10. A protected agent is refused before it is stopped, closing others says which ones stayed, and changing its model keeps the protection.

## 0.10-143

- **Keys go where you mean them on the Mac:** letters act on agents only while the agent list has the keyboard, holding Command-K down no longer answers its own question, and an agent that opens because yours was closed elsewhere no longer takes what you are typing.
- **The stop and close question** can be answered with a click and on any keyboard layout, comes forward when asked from another window, goes away when you leave the window, and no longer counts the Task subagents of Claude Code, which end with their agent.
- **Secrets of an agent:** the edit dialog lists your secrets to tick, as the preset editor does, in place of a text field. A pattern can still be typed.

## 0.10-142

- **Agent verbs as letters on the Mac:** in the agent list, `n` starts a new agent, `x` stops the selected one (or closes it when it has exited), `X` closes every exited agent, `r` resumes an exited one, `e` edits it and `l` protects it from being closed.
- **Answers with letters:** stopping or closing an agent now asks with one key per answer instead of a button: `a` takes the subagents too, `o` only this agent, `k` only its subagents, `e` closes only the subagents that have exited, and any other key cancels.
- **Close protection:** Shift-Command-P, `l` in the agent list, or the agent's own menu marks an agent that close must not touch. It shows a lock beside its row and `X` leaves it alone. Needs a server that knows the label; an older one says so.

## 0.10-141

- **Tab now moves between the message box and the agent list on the Mac,** instead of landing on a button. In the agent list the arrow keys move and open/collapse rows, Return opens the selected agent's message box and Escape goes back to it.
- **Close all exited agents:** Option-Shift-Command-Delete, or the Agent menu, closes every exited agent on the server after asking. Nothing running is stopped; transcripts are kept.

## 0.10-140

- **Keys in an agent's context menu on the Mac:** a right click on an agent shows the key beside Pin, Edit, Stop agent and Close when that agent is the open one. Clone, Compact, Clear and Resume have no key, so they show none.

## 0.10-139

- **Shortcuts on the Mac:** Command-P pins and unpins the open agent, Command-K stops it (it resumes later), Command-R moves the keyboard to the agent list, and Option-Command-Up and Option-Command-Down still switch agents. In the agent list, Command-Right and Command-Left expand and collapse the way the arrow keys do.

## 0.10-138

- **The cursor follows the agent on the Mac:** choosing an agent in the list, or making one, puts the cursor in its message box, as Command with a digit already did. Moving through the list with the arrow keys keeps the keyboard in the list.

## 0.10-137

- **Version numbers:** the app now has the first two parts of rafiki's version, and a build number that rises with every release. This is 0.10, build 137. "About Rafiki" also names the exact rafiki release the app was built for.

## 0.9.29-1

- **Presets, choosing names:** "Only these" for tools, skills, MCP servers and secrets now opens one list with checkboxes and a search field, on the phone and on the Mac. Type a name or a pattern that is not in the list to add it.
- **Presets, Claude's own tools:** a preset of kind claude has a row for Claude Code's own servers and tools, with the same list as the new agent form. "Default" leaves the choice to the server. This needs rafiki 0.9.28 on the server; the row says so on an older one.

## 0.9.28-1

- **Claude's own tools for a new agent:** the new agent form has a row for them when the kind is claude. It shows what the agent will get by default or from the preset, and opens the list to change it for this agent. Saving the form as a preset keeps the choice. This needs rafiki 0.9.28 on the server; the row says so on an older one.
- **A change of Claude's own tools** no longer waits for the agent's background jobs to end: Claude restarts after its turn, and the jobs go on. This needs rafiki 0.9.28 on the server.

## 0.9.27-2

- **Claude's own tools:** on the Mac, a click on the checkbox of a server that has tools, or on the one of the built-in tools, did nothing. It works now, and a click on the name of a tool switches it too.

## 0.9.27-1

- **Claude's own tools:** choose in the settings of a Claude agent which of Claude Code's own servers and tools it gets, with the size of each. "Change…" beside such a server in the context list opens the same choice. A change to an agent that is not stopped takes effect when Claude is idle: it restarts with the same conversation and reads it again at full price. When a command or a subagent of Claude still runs in the background, the app says that the change waits for it. This needs rafiki 0.9.27 on the server and on the machine that runs the agent.

## 0.9.26-1

- **What fills the context:** click the context ring to see it. The list shows what an agent carries before any conversation (tools by server, system prompt, instruction files), what the conversation takes, the largest single items, how much is free, and when the server warns the agent. This needs a server with rafiki 0.9.26, also for the next points.
- **Overhead warning:** an orange triangle in the list of agents marks an agent whose tools and instructions take a large part of its context, or have grown a lot since the last time.
- **Context ring:** it knows the size of the context for models from OpenRouter. It showed only a number of tokens before.

## 0.9.25-8

- **Tasks:** a list with more than a thousand tasks opens quickly. Tasks that have a name show it.

## 0.9.25-7

- **Tasks in the conversation:** while an agent has open tasks, a line above the message box says how far it is and what goes on now. A click shows the list: who works on each task, what it waits for, and what waits for it. A flag marks a task that is still open although its agent has stopped. The conversation of a subagent shows the task it was started for.
- **All tasks:** "Tasks" in the View menu on the Mac and in the menu on the phone lists the tasks of projects and running agents, and below them the old lists. Search the text of every task, or show only those that are ready to start, waiting, in progress or in need of attention.
- **iPad:** the list of what an agent waits for opens above its line. It opened below, partly off the screen.

## 0.9.25-6

- **New agent:** the form asks for a model where the server has no default one. It offered "Default" before, and the server then refused the agent.

## 0.9.25-5

- **Select any part of a message:** drag across paragraphs, lists and code on the Mac, or hold a word and move the handles on the phone, and copy exactly that. Only a table is still selected cell by cell. Long conversations also open in half the time and scroll more smoothly.
- **Questions:** an answer goes through the first time when the question changed while it was open, also after your own reply. The first try was refused before. A line says when the question itself changed.

## 0.9.25-4

- When the agent you had open was closed while the app was not connected, the app returns to the list, on the Mac to another agent. It showed an old conversation with an error before.

## 0.9.25-3

- **Privacy policy:** About links to it. It says what the app sends, to whom, and what the push relay keeps.

## 0.9.25-2

- **Questions:** when an agent answers your reply, the notification on the Mac shows what it wrote. It showed only the title of the question before. The phone does the same with a newer server than rafiki 0.9.25.

## 0.9.25-1

- **For you:** one list of what waits for you: questions, memory approvals, and the results that agents recorded when they finished. It replaces the list of questions, in the menu on the phone and in the server list on the Mac. A result leaves the list when you open its agent or dismiss it, on all your devices. This needs a server with rafiki 0.9.25, also for the next points.
- **Results and trouble:** a notification says that an agent recorded a result, failed, or used up its budget. The one about trouble goes away when the trouble is over. Each kind can be turned off, under Notifications on the phone and in the settings on the Mac.
- **Mac:** "For you" says when a phone no longer gets notifications, and what to do on it.
- The number on the icon of the phone counts everything in "For you", not only questions.
- **Memory approvals on the phone:** a change that an agent proposes to your standing instructions arrives as a notification, and a tap opens it. You can turn these off under Notifications.

## 0.9.24-1

- **Messages from agents:** an agent can tell you something that needs no answer, for example that a build is out. It arrives as a notification on the Mac, or on the phone when nobody is at the Mac, and a tap opens the agent. You can turn these off under Notifications on the phone and in the settings on the Mac. This needs a server with rafiki 0.9.24.
- **Phone:** a tapped notification closes an open form that would cover what it opens. A form with something typed in it stays.

## 0.9.23-2

- **Phone:** a notification that arrives while the app is open shows once. Some versions of iOS showed it twice.
- **Phone:** the number on the icon follows an answer given in the app. It kept the old number before.

## 0.9.23-1

- **Notifications on the phone:** a question of an agent reaches an iPhone or iPad when the app is closed, and a tap opens it. Turn it on for each server under Notifications in the menu. The text is encrypted for your phone, and the number on the icon says how many questions wait. This needs a server with rafiki 0.9.23.
- While you work at the Mac, the phone waits 45 seconds, and stays silent when you answer there.

## 0.9.22-2

- **Questions on the Mac:** the Answer button is at the top right, so a long question needs no scrolling to answer it.

## 0.9.22-1

- **Memory approvals follow the server:** a change that an agent proposes to your standing instructions appears by itself. The Mac also posts a notification, which you can turn off in the settings.
- **Fork of a closed agent:** the form fills in its directory, preset, model, budget and executor. This needs a server with rafiki 0.9.22.

## 0.9.21-8

- **Search conversations** (Shift-Command-F): find a passage in any stored conversation, also of closed agents and subagents, and open it at that message.
- **Fork from a past conversation:** a new agent continues from its last finished turn or from an answer you choose, also when the old agent is closed.
- **Memory approvals:** see what agents want to change in your standing instructions, with the added and removed lines, and approve or reject it.
- **Memory:** browse, search, edit, rename and delete memories, and restore deleted ones.
- **Secrets:** define the secrets that agents may use, store their values, and import definitions from Vault. A stored value is never shown.
- Search, memories, secrets and presets are together in one library window.
- The window always has an agent open, and Control-1 to Control-9 return to the agent that was last open on that server.

## 0.9.21-3

- The first Mac app that updates itself.
- The app has an icon: an acacia at sunset.
- The menu bar always has the tree of agents, and the app always starts with a window.
