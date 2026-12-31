-- Example StoGram configuration.
--
-- Copy this to:
--   $XDG_CONFIG_HOME/stogram/init.lua
--   or ~/.config/stogram/init.lua
--
-- Or pass it explicitly:
--   stogram --config examples/init.lua

local st = require("stogram")

-- ── Options ───────────────────────────────────────────────────────────

-- Follow the terminal's configured palette and default fg/bg.
-- st.options.set("theme.mode", "terminal") -- equivalent to --terminal-colors

-- Read an option back:
-- local theme = st.options.get("theme.mode") -- "default" | "terminal"

-- ── Keymaps ───────────────────────────────────────────────────────────

-- Bind a built-in action. Normal bindings take (mode, focus, chord, action):
st.keymap.set("normal", "messages", "<C-r>", "refresh_chat_info")

-- Non-Normal modes ignore focus, so the shorter form works:
-- st.keymap.set("insert", "<M-e>", "input_edit_external")

-- Chord notation supports sequences, modifiers, and named keys:
--   "g r", "<C-x>", "<M-e>", "<S-Enter>", "<Space>", "G", "?"

-- Remove a user override; removing a default chord hides it:
-- st.keymap.del("normal", "messages", "<C-r>")

-- ── Custom actions ────────────────────────────────────────────────────

st.action.create("send_gm", function(ctx)
    -- Prefer the Telegram @username; fall back to the display name.
    local name = st.username(ctx.chat_id)
    if name == "" then
        name = st.display_name(ctx.chat_id)
    end
    if name == "" then
        st.notify("Chat has no username or display name")
        return
    end
    st.send_message(string.format("GM %s", name), ctx.chat_id)
end, { description = "send GM <name> to the active chat" })

-- Bind the custom action just like a built-in one:
st.keymap.set("normal", "messages", "<M-g>", "send_gm")

-- Reply with `/report` to the message under the cursor. The third argument to
-- st.send_message is an optional reply_to_message_id.
st.action.create("reply_report", function(ctx)
    if ctx.message_id == 0 then
        st.notify("No message under cursor")
        return
    end
    st.send_message("/report", ctx.chat_id, ctx.message_id)
end, { description = "reply /report to the message under cursor" })

st.keymap.set("normal", "messages", "<M-r>", "reply_report")

-- Start-up feedback (visible as a notification once the UI draws):
st.notify("Loaded examples/init.lua")
