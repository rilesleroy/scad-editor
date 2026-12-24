package app

import "core:fmt"
import "core:strings"
import "z:brain"
import "z:platform"
import "z:ui"

KEY_COUNT :: 6

Key_Slot :: struct {
	secret: string,
	title:  string,
	about:  string,
	key:    string,
}

KEY_SLOTS := [KEY_COUNT]Key_Slot {
	{secret = brain.JEV_SECRET, title = "TypeSafe Jev", about = "Picks tools and fills values"},
	{secret = brain.LLM_SECRET, title = "Anthropic", about = "Builds larger designs from a description"},
	{secret = brain.LLM_MODEL_SECRET, title = "Anthropic model", about = "Chosen for you unless you name one", key = brain.LLM_SECRET},
	{secret = brain.OPENAI_SECRET, title = "OpenAI", about = "Builds larger designs from a description"},
	{secret = brain.OPENAI_MODEL_SECRET, title = "OpenAI model", about = "Chosen for you unless you name one", key = brain.OPENAI_SECRET},
	{secret = platform.SPEECH_SECRET, title = "ElevenLabs", about = "Dictation"},
}

secret_known :: proc(a: ^App, secret: string) -> bool {
	for slot, i in KEY_SLOTS {
		if slot.secret == secret {
			return a.key_known[i]
		}
	}
	return false
}

designer_secret :: proc(a: ^App) -> string {
	anthropic, openai := secret_known(a, brain.LLM_SECRET), secret_known(a, brain.OPENAI_SECRET)
	if anthropic && openai {
		return a.host.secret_get(brain.LLM_PROVIDER_SECRET) == brain.OPENAI_SECRET ? brain.OPENAI_SECRET : brain.LLM_SECRET
	}
	return openai ? brain.OPENAI_SECRET : anthropic ? brain.LLM_SECRET : ""
}

designer_choice :: proc(a: ^App, c: ^ui.Ctx) {
	if !secret_known(a, brain.LLM_SECRET) || !secret_known(a, brain.OPENAI_SECRET) {
		return
	}
	at := designer_secret(a) == brain.OPENAI_SECRET ? 1 : 0
	if ui.row(c, {w = ui.FILL, gap = 8, align = .Center}) {
		ui.label(c, "Larger designs use", .Body, w = ui.FILL)
		if ui.tabs(c, "designer", &at, {"Anthropic", "OpenAI"}) && a.host.secret_set != nil {
			a.host.secret_set(brain.LLM_PROVIDER_SECRET, at == 1 ? brain.OPENAI_SECRET : brain.LLM_SECRET)
		}
	}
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
	refused := refusal(a, .Online)
	if refused != "" {
		ui.paragraph(c, fmt.tprintf("%s Everything else works without keys.", refused), .Small, c.theme.muted, w = ui.FILL)
		for slot, i in KEY_SLOTS {
			if a.key_known[i] && slot.key == "" {
				if ui.scope(c, i) {
					if ui.row(c, {w = ui.FILL, gap = 8, align = .Center}) {
						ui.label(c, slot.title, .Body)
						ui.label(c, "Saved, not used here", .Small, c.theme.muted, w = ui.FILL)
						if ui.button(c, "Remove", .Flat) {
							key_store(a, i, "")
						}
					}
				}
			}
		}
		looks_body(a, c)
		return
	}
	ui.paragraph(c, "Everything works without keys. Keys stay in this device's secret store and are never shown again.", .Small, c.theme.muted, w = ui.FILL)
	designer_choice(a, c)
	for slot, i in KEY_SLOTS {
		if (slot.key != "" && slot.key != designer_secret(a)) || (slot.secret == platform.SPEECH_SECRET && !platform.SPEECH_KEYED) {
			continue
		}
		plain := slot.key != ""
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
					hint := "Replace the saved key" if a.key_known[i] else "Paste a key"
					if plain {
						hint = a.host.secret_get(slot.secret) if a.key_known[i] else "Type a model name"
					}
					r := ui.text_field(c, "key", &a.keys[i], hint, secret = !plain)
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
	looks_body(a, c)
}

looks_body :: proc(a: ^App, c: ^ui.Ctx) {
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
		note := refusal(a, .Keys)
		ui.toast(&a.gui, note if note != "" else "The key could not be stored.", .Error)
	}
}
