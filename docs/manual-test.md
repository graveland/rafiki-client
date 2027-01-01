# Manual test

Run the Mac app and the phone app against a real `rafikid` and follow each line. Each line
is an action and what should happen.

- Add a server with a wrong token: the form refuses to save and says the token is wrong.
- Add the same server with the right token: it is saved, checked with one `ListChildren`,
  becomes active and the agent list loads.
- Open a running agent and scroll up: two older pages load as you reach the top while the
  visible rows stay in place. An arrow at the bottom right goes back to the newest row; it is
  filled when a message came in below, and gone at the bottom.
- Send a message with Send: it goes as a STEER and the transcript shows it. Queue a
  message with Queue: it goes as a PROMPT. Start a turn and press Stop turn: the turn
  stops and the agent stays.
- Type `/clear` and press Return: it is sent as a PROMPT and the transcript is cleared.
- Restart `rafikid` while the app is open: the agent list and transcript come back by
  themselves and the header stops saying Reconnecting.
- Switch Wi-Fi off and on: the app reconnects by itself after the network returns.
- Sleep and wake the Mac: the session resumes and the agent list refreshes.
- Put the phone in the background for ten minutes, then return: the app refreshes the
  agent list and transcript.
- Answer or withdraw a question on the web while its sheet is open in the app: the sheet
  moves to the next question, or closes when none is left. With text typed for it, the
  page stays and keeps the text.
- Answer a question group with Accept all recommended: every member is answered at the
  revisions in the drafts, and the button is gone once any member has its own pick or
  comment.
- Expire a token with `rafiki token revoke` and sign in again with text in the composer:
  the sign-in form shows over the content, the cache and the composer text survive, the
  new session is used for sending, and the text sends.
- Spawn an agent with a preset: the preset sets the kind, the agent is created, the form
  shows any daemon warnings, the prompt is sent as a PROMPT, and the new agent is
  selected.
- Open the new agent form again: the preset, directory and executor of the last agent are
  filled in, and another preset brings back the directory and executor it was last used with.
  An executor that is no longer connected has to be chosen again before the agent can be made.
- Change the model or budget in the new agent form and choose "Save as preset": the editor
  opens with those choices, and the saved preset becomes the form's preset.
- In the new agent form with kind claude, the row "Claude's own tools" shows what the agent will
  get, such as `Default: claude_docs, 4 built-in` or `Preset: linear, all built-in`. Open it,
  change a tool and press Done: the row loses its prefix and the new agent gets only what was
  ticked. With nothing changed neither list is sent, "Use default" or "Use preset" goes back to
  the daemon's choice, and another agent created from the form starts from the default again. A
  fork has no such row, a form without a directory opens the checklist with a request for one,
  and an older server shows "Needs a newer server" and does not open it. Saving the form as a
  preset carries the changed choice, and editing that preset keeps both lists.
- Presets, in the View menu on the Mac and in the menu on the phone: make, edit, duplicate and
  delete one. Names with a colon are worker seats, listed only when asked for. A preset that
  changed somewhere else since it was opened is not overwritten.
- In the preset editor with kind claude, the row "Claude's own tools" reads `Default` when neither
  list is set, and otherwise both parts, such as `claude_docs, linear (4 tools), 6 built-in` or
  `no Claude servers, default built-in`. "List tools in" starts at the last directory used on the
  server and changing it is no change to the preset. Open the checklist: it starts from the
  preset's lists and the daemon's default, change one list and press Done, and the row shows the
  new list; an untouched list stays as it was, also a name the machine does not have, "Use
  default" clears both lists, and unticking every name stores an empty list. Save stores the lists
  with the rest of the preset, a duplicate keeps them, and an older server reads "Needs a newer
  server" and still keeps the stored lists.
- In the preset editor, choose "Only these" for Secrets, Tools, Skills or MCP servers: one row
  "Chosen" shows the names when there are one or two, a count such as `5 names` for more, and
  "None yet" for an empty list. It opens a sheet with a search field, which ticks and unticks
  rows at once and adds a typed name that is not a row with `Add "<name>"` or Return, on the
  phone and on the Mac. The stored names keep their order and a new name goes to the end as a
  ticked row that can be unticked at once, an unknown stored name (not a pattern, and not a
  tool) reads "not known here" and keeps its row when unticked, and a list with no names at all
  reads "Type a name to add it." Save stores the list; the three modes and what a save sends are
  unchanged.
- Edit an agent: the dialog opens on its current name, budget and settings, Save sends only
  what changed, and a refused value keeps the dialog open with the rest still typed.
- Pin three agents, one with subagents: they move to the top, a drag puts them in order, the
  order survives a restart, and Command-1 to Command-3 open them with the cursor in the
  message box.
- On the Mac click an agent in the list and then create one: the cursor is in its message box
  each time. Move through the list with Up and Down: the selection moves and the keyboard stays
  in the list. Command-R puts the keyboard in the list, Command-Right and Command-Left expand
  and collapse the rows there, Option-Command-Up and Option-Command-Down switch agents, Command-P pins the
  open agent and Command-K stops it after asking.
- On the Mac hold Command-K down on an agent with running subagents: the question stays and
  nothing stops. Ask from the library window: the main window comes forward with the question,
  and switching to another window takes it back.
- On the Mac close the open agent from the cockpit while typing to it: another agent opens and
  its message box stays empty. Stop the server while typing: letters do nothing until the
  agent list has the keyboard.
- Watch an agent work: its row and the line above the message box move, the line names what
  runs, a command that exits non-zero is orange with its code, and a call that did not go
  through is red.
- Click the line of a waiting agent: it lists the jobs with their command, machine and time,
  the wakeups or the busy subagents, and "Show in transcript" goes to the call that started
  one. An open question or a reached budget opens its own dialog.
- The ring beside Send shows how full the agent's context window is, orange from the level where
  rafiki warns the agent and red from 90%. A click gives the numbers with Compact and Clear, and
  an agent past its warning level shows the percentage in the list.
- On the phone, a badge over the agent list counts what waits for you: questions, memory approvals
  and results. It opens the question that has waited longest, or without one the list, which is also
  "For you" in the menu.
- Click the Claude usage gauges: the popover says when each limit resets.
- Change the model in Edit: a Claude agent restarts on another `claude-` model and stays the
  same agent; any other change puts a new agent in its place, with its name, pin, subagents
  and conversation. The dialog says which before Save.
- Clone an agent: the copy opens with the conversation and the source goes on as it was.
- Clear and compact a conversation from the menu; Clear asks first.
- Pick a model in the new agent form: search by part of a name, change a filter, and pick
  with the arrow keys and Return on the Mac.
- Stop an agent with a rate limit: its row and its transcript say when the daemon resumes it.
- Stop and close an agent that has subagents: Stop agent and Close ask first,
  name the agent and offer "and its N subagents"; Close stops a live agent before closing.
- On the Mac check that the app starts with its main window open, that a click on the Dock icon
  reopens it after it was closed, and that it is open again after quitting with it closed.
- On the Mac check that the menu bar tree is always there and shows the number of questions
  awaiting an answer, but no number at zero, the Quick prompt shortcut opens its panel, sends,
  and closes the panel on a second press, the question popup appears without taking keyboard focus, and a new
  question arrives as a notification.
- On a phone turn on notifications for a server and send a test. With the app closed, a question
  arrives with its text and a tap opens it, also one of a server that is not open. Answer one on the
  Mac within 45 seconds of input there: the phone stays silent. Sign out: nothing arrives any more.
- Reply to a question without answering it. When the agent replies, the notification shows its reply
  under the title of the question, on the Mac and on the phone.
- Ask an agent to call `notify_operator`. The Mac posts its message, a click opens the agent, and
  the phone stays silent. With nobody at the Mac it arrives on the phone, and a tap opens the agent,
  also over an open sheet. With "Messages from agents" off nothing arrives, and questions still do.
- Let an agent record a result (`agent_result`) with nobody at the Mac. It arrives on the phone, a tap
  opens the agent, and the result leaves "For you" on the phone and the Mac. Dismiss another one with
  a swipe: the number on the icon goes down. While the conversation of an agent is open its result
  shows no notification and does not wait in the list.
- Let an agent fail, for example with a model that does not exist. The notification about it goes away
  when the agent works again.
- Let an agent propose a change of an instruction with the phone app closed. A tap opens the
  proposal. While it waits its notification stays when the app is opened, and once it is approved in
  the app or on the Mac it goes away.
- Press Command-Shift-R in another app: Rafiki comes forward with the cursor in the message
  box, also from hidden, minimized and closed. A second press hides it and the other app has
  the keyboard again. The quick prompt still opens while Rafiki is hidden.
- About: Licenses lists the libraries in the app, and each one opens its license.
- Open the Mac app: the list of servers is hidden, the toolbar button shows it, and Control-1 to
  Control-9 switch servers either way.
- Search conversations, with Shift-Command-F on the Mac and in the menu on the phone: without a query
  it lists all conversations, also of closed agents, and expands those that started others. A query
  finds a passage in the middle of a long conversation, marks the words, and opens at the message
  that has them; older messages load at the top, and "Show the rest of the conversation" at the
  bottom. "Open agent" shows the agent, and on the phone Back returns to the results.
- Fork from a conversation in the search, one of a closed agent and one of a running one: "Fork" in the
  header (the menu on the phone) continues after the last finished turn, and the branch button below an
  answer continues after that answer. The form names the conversation, and the new agent opens with the
  history up to there. The directory, preset, model and budget are those of the source, also for the
  closed agent. A side conversation of an agent has neither button.
- Let an agent change a memory below `user.auto-load`: "Memory approvals", in the View menu on the Mac
  and in the menu on the phone, lists it. The proposal shows the removed and added lines, spells out
  characters that cannot be seen, and leaves the list once it is approved or rejected. When the agent
  proposes another text while the first is open, the buttons are off until the new text is shown. The
  open list shows a new proposal by itself, also after the app was idle for more than ten minutes. The
  Mac posts a notification that names the agent; a click opens the list, and it goes away once the
  proposal is decided.
- Memory, in the View menu on the Mac and in the menu on the iPad: open the tree, edit a memory, go to
  another one and back: the text is still there and an orange dot marks the row until it is saved.
  Change the same memory with `rafiki memory put` before saving: the save is refused and the text
  stays. Make, rename, delete and restore a memory, and search for a word in one.
- Give an agent tasks with dependencies and start subagents for some of them: the line above the message
  box counts the finished ones and changes by itself. The list behind it names the subagents and their
  state, a number after "Waits for" goes to that task, and finished tasks are folded. Let a subagent end
  without changing its task: the task gets a flag. The subagent's own line names its task and opens the
  list of its parent.
- Tasks, in the View menu on the Mac and in the menu on the phone: projects and running agents with
  open tasks first, old lists folded, with the names of closed agents. Search for a word of a finished
  task, and try each filter.
- Secrets, in the View menu on the Mac: make one with two fields, one of them not hidden, and type the
  values. The list says when a field has no value. Edit it: the values are not shown, an empty field
  keeps the stored one. A value under 8 bytes cannot be saved while it is hidden.
- On the Mac an agent is always open while there is one. Start the app, press Control-1 and Control-2,
  and click the servers in the sidebar: each time the agent that was last open on that server shows.
  Close the open agent: the first pinned one opens, or else the first of the list.
- With the question window open, Command-` (or your own shortcut for "Move focus to next window")
  goes between it and the main window.
