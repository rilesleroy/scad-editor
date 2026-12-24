package app

import "core:strings"
import "z:brain"
import "z:platform"
import "z:ui"

KEY_COUNT :: 3

Key_Slot :: struct {
	secret: string,
	title:  string,
	about:  string,
}

KEY_SLOTS := [KEY_COUNT]Key_Slot {
	{brain.JEV_SECRET, "TypeSafe Jev", "Picks tools and fills values"},
	{brain.LLM_SECRET, "Anthropic", "Builds larger designs from a description"},
	{platform.SPEECH_SECRET, "ElevenLabs", "Dictation"},
}

keys_refresh :: proc(a: ^App) {
	a.keys_read = true
	for slot, i in KEY_SLOTS {
		ui.text_clear(&a.keys[i])
		a.key_known[i] = false
		if a.host != nil && a.host.secret_get != nil {
			value := a.host.secret_get(slot.secret)
			a.key_known[i] = len(value) > 0
		}
	}
}

settings_body :: proc(a: ^App, c: ^ui.Ctx) {
	if !a.keys_read {
		keys_refresh(a)
	}
	ui.heading(c, 1, "Service keys")
	ui.paragraph(c, "Everything works without keys. Keys stay in this device's secret store and are never shown again.", .Small, c.theme.muted, w = ui.FILL)
	for slot, i in KEY_SLOTS {
		if ui.scope(c, i) {
			if ui.column(c, {w = ui.FILL, gap = 4, pad = {0, 4, 0, 4}}) {
				if ui.row(c, {w = ui.FILL, gap = 8, align = .Center}) {
					ui.label(c, slot.title, .Body)
					ui.label(c, slot.about, .Small, c.theme.muted, w = ui.FILL)
					if a.key_known[i] {
						ui.icon_label(c, .Check, c.theme.text, 14)
						ui.label(c, "Saved", .Small)
					}
				}
				if ui.row(c, {w = ui.FILL, gap = 6, align = .Center}) {
					r := ui.text_field(c, "key", &a.keys[i], "Replace the saved key" if a.key_known[i] else "Paste a key", secret = true)
					typed := strings.trim_space(ui.text_string(&a.keys[i]))
					if typed != "" {
						if ui.button(c, "Save", .Primary) || r.submitted {
							key_store(a, i, typed)
						}
					} else if a.key_known[i] {
						if ui.button(c, "Remove", .Flat) {
							key_store(a, i, "")
						}
					}
				}
			}
		}
	}
	ui.heading(c, 2, "Appearance")
	changed := ui.toggle(c, "Reduce motion", &a.gui.reduced_motion)
	changed = ui.toggle(c, "Reduce transparency", &a.gui.reduced_transparency) || changed
	changed = ui.toggle(c, "Open in orthographic view", &a.ortho_default) || changed
	if changed {
		settings_store(a)
	}
}

key_store :: proc(a: ^App, i: int, value: string) {
	if a.host == nil || a.host.secret_set == nil {
		ui.toast(&a.gui, "Keys cannot be stored on this device.", .Error)
		return
	}
	a.host.secret_set(KEY_SLOTS[i].secret, value)
	keys_refresh(a)
	if value != "" && !a.key_known[i] {
		ui.toast(&a.gui, "The key could not be stored.", .Error)
	}
}
