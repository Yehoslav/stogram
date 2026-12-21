package main

import "core:encoding/json"
import "core:fmt"

import "tdlib"

extract_file_from_obj :: proc(obj: json.Object, sub_key: string) -> (file_id: i32, path: string) {
	target: json.Object
	if len(sub_key) > 0 {
		sub, ok := tdlib.get_object(obj, sub_key)
		if !ok {return}
		target = sub
	} else {
		target = obj
	}
	if fid, _ := tdlib.get_int(target, "id"); fid != 0 {
		file_id = i32(fid)
	}
	if loc, ok := tdlib.get_object(target, "local"); ok {
		path, _ = tdlib.get_string(loc, "path")
	}
	return
}

extract_file_name :: proc(obj: json.Object, sub_key: string) -> string {
	target: json.Object
	if len(sub_key) > 0 {
		sub, ok := tdlib.get_object(obj, sub_key)
		if !ok {return ""}
		target = sub
	} else {
		target = obj
	}
	name, _ := tdlib.get_string(target, "file_name")
	return name
}

extract_caption :: proc(content_obj: json.Object) -> string {
	if cap_obj, ok := tdlib.get_object(content_obj, "caption"); ok {
		if t, ok := tdlib.get_string(cap_obj, "text"); ok && t != "" {
			return t
		}
	}
	return ""
}

extract_thumbnail_from_obj :: proc(obj: json.Object, sub_key: string) -> (file_id: i32, path: string) {
	sub, ok := tdlib.get_object(obj, sub_key)
	if !ok {return}
	if file_obj, file_ok := tdlib.get_object(sub, "file"); file_ok {
		return extract_file_from_obj(file_obj, "")
	}
	return extract_file_from_obj(sub, "")
}

ParsedContent :: struct {
	content_str:              string,
	media_type:               MediaType,
	file_id:                  i32,
	file_local_path:          string,
	file_name:                string,
	caption:                  string,
	thumbnail_file_id:    i32,
	thumbnail_local_path: string,
	prefer_thumbnail:     bool,
}

parse_message_content :: proc(content_obj: json.Object) -> ParsedContent {
	result: ParsedContent
	ct, _ := tdlib.get_type(content_obj)
	switch ct {
	case "messageText":
		if text_obj, ok := tdlib.get_object(content_obj, "text"); ok {
			if text, ok := tdlib.get_string(text_obj, "text"); ok {
				result.content_str = text
			}
		}
	case "messageSticker":
		result.media_type = .Sticker
		if sticker_obj, ok := tdlib.get_object(content_obj, "sticker"); ok {
			if emoji, ok := tdlib.get_string(sticker_obj, "emoji"); ok {
				result.content_str = emoji
			} else {
				result.content_str = "🖼️"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(sticker_obj, "sticker")
			if fmt_obj, fmt_ok := tdlib.get_object(sticker_obj, "format"); fmt_ok {
				fmt_type, _ := tdlib.get_type(fmt_obj)
				result.prefer_thumbnail =
					fmt_type == "stickerFormatTgs" || fmt_type == "stickerFormatWebm"
			}
			result.thumbnail_file_id, result.thumbnail_local_path = extract_thumbnail_from_obj(
				sticker_obj,
				"thumbnail",
			)
		}
	case "messagePhoto":
		result.media_type = .Photo
		if photo_obj, ok := tdlib.get_object(content_obj, "photo"); ok {
			if sizes_arr, ok := tdlib.get_array(photo_obj, "sizes"); ok {
				for i := len(sizes_arr) - 1; i >= 0; i -= 1 {
					if sz, ok := sizes_arr[i].(json.Object); ok {
						if sz_file, ok := tdlib.get_object(sz, "photo"); ok {
							result.file_id, result.file_local_path = extract_file_from_obj(
								sz_file,
								"",
							)
							if result.file_id != 0 do break
						}
					}
				}
			}
		}
		result.caption = extract_caption(content_obj)
		result.content_str = "[Photo]"
		if result.caption != "" {
			result.content_str = fmt.tprintf("[Photo] %s", result.caption)
		}
	case "messageVideo":
		result.media_type = .Video
		if video_obj, ok := tdlib.get_object(content_obj, "video"); ok {
			if dur, _ := tdlib.get_int(video_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Video %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Video]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(video_obj, "video")
			result.file_name = extract_file_name(content_obj, "video")
			result.prefer_thumbnail = true
			result.thumbnail_file_id, result.thumbnail_local_path = extract_thumbnail_from_obj(
				video_obj,
				"thumbnail",
			)
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {
			result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)
		}
	case "messageVideoNote":
		result.media_type = .VideoNote
		if vn_obj, ok := tdlib.get_object(content_obj, "video_note"); ok {
			if dur, _ := tdlib.get_int(vn_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Video Note %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Video Note]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(vn_obj, "video")
			result.file_name = extract_file_name(content_obj, "video_note")
			result.prefer_thumbnail = true
			result.thumbnail_file_id, result.thumbnail_local_path = extract_thumbnail_from_obj(
				vn_obj,
				"thumbnail",
			)
		}
	case "messageAudio":
		result.media_type = .Audio
		if audio_obj, ok := tdlib.get_object(content_obj, "audio"); ok {
			title, _ := tdlib.get_string(audio_obj, "title")
			performer, _ := tdlib.get_string(audio_obj, "performer")
			if title != "" && performer != "" {
				result.content_str = fmt.tprintf("[Audio: %s — %s]", performer, title)
			} else if title != "" {
				result.content_str = fmt.tprintf("[Audio: %s]", title)
			} else {
				result.content_str = "[Audio]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(audio_obj, "audio")
			result.file_name = extract_file_name(content_obj, "audio")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {
			result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)
		}
	case "messageVoiceNote":
		result.media_type = .VoiceNote
		if vn_obj, ok := tdlib.get_object(content_obj, "voice_note"); ok {
			if dur, _ := tdlib.get_int(vn_obj, "duration"); dur > 0 {
				mins := dur / 60
				secs := dur % 60
				result.content_str = fmt.tprintf("[Voice %d:%02d]", mins, secs)
			} else {
				result.content_str = "[Voice]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(vn_obj, "voice")
			result.file_name = extract_file_name(content_obj, "voice_note")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {
			result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)
		}
	case "messageDocument":
		result.media_type = .Document
		if doc_obj, ok := tdlib.get_object(content_obj, "document"); ok {
			if fn, ok := tdlib.get_string(doc_obj, "file_name"); ok && fn != "" {
				result.content_str = fmt.tprintf("[Document: %s]", fn)
			} else {
				result.content_str = "[Document]"
			}
			result.file_id, result.file_local_path = extract_file_from_obj(doc_obj, "document")
			result.file_name, _ = tdlib.get_string(doc_obj, "file_name")
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {
			result.content_str = fmt.tprintf("%s %s", result.content_str, result.caption)
		}
	case "messageAnimation":
		result.media_type = .Animation
		if anim_obj, ok := tdlib.get_object(content_obj, "animation"); ok {
			result.content_str = "[GIF]"
			result.file_id, result.file_local_path = extract_file_from_obj(anim_obj, "animation")
			result.file_name = extract_file_name(content_obj, "animation")
			result.prefer_thumbnail = true
			result.thumbnail_file_id, result.thumbnail_local_path = extract_thumbnail_from_obj(
				anim_obj,
				"thumbnail",
			)
		}
		result.caption = extract_caption(content_obj)
		if result.caption != "" {
			result.content_str = fmt.tprintf("[GIF] %s", result.caption)
		}
	case "messageLocation":
		result.media_type = .Location
		if loc_obj, ok := tdlib.get_object(content_obj, "location"); ok {
			lat, _ := tdlib.get_double(loc_obj, "latitude")
			lng, _ := tdlib.get_double(loc_obj, "longitude")
			result.content_str = fmt.tprintf("[📍 %.4f, %.4f]", lat, lng)
		}
	case "messageContact":
		result.media_type = .Contact
		if contact_obj, ok := tdlib.get_object(content_obj, "contact"); ok {
			first, _ := tdlib.get_string(contact_obj, "first_name")
			last, _ := tdlib.get_string(contact_obj, "last_name")
			name := first
			if last != "" {name = fmt.tprintf("%s %s", first, last)}
			result.content_str = fmt.tprintf("[Contact: %s]", name)
		}
	case "messagePoll":
		result.media_type = .Poll
		if poll_obj, ok := tdlib.get_object(content_obj, "poll"); ok {
			if q_obj, ok := tdlib.get_object(poll_obj, "question"); ok {
				if q, ok := tdlib.get_string(q_obj, "text"); ok && q != "" {
					result.content_str = fmt.tprintf("[Poll: %s]", q)
				} else {
					result.content_str = "[Poll]"
				}
			} else {
				result.content_str = "[Poll]"
			}
		}
	case "messageDice":
		result.media_type = .Dice
		if emoji, ok := tdlib.get_string(content_obj, "emoji"); ok {
			if val, _ := tdlib.get_int(content_obj, "value"); val > 0 {
				result.content_str = fmt.tprintf("%s %d", emoji, val)
			} else {
				result.content_str = emoji
			}
		}
	case "messageGame":
		result.media_type = .Game
		if game_obj, ok := tdlib.get_object(content_obj, "game"); ok {
			if title, ok := tdlib.get_string(game_obj, "title"); ok && title != "" {
				result.content_str = fmt.tprintf("[Game: %s]", title)
			} else {
				result.content_str = "[Game]"
			}
		}
	case:
		result.content_str = fmt.tprintf("[%s]", ct)
	}
	return result
}
