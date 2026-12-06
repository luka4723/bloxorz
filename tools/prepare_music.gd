extends SceneTree

# Rebuild with Godot --headless --path . --script res://tools/prepare_music.gd.
const SOURCE := "res://assets/audio/bg_music.mp3"
const OUTPUT := "res://assets/audio/bg_music_loop.res"
const BPM := 116.0
const LOOP_START_BEAT := 32
const LOOP_END_BEAT := 240
const INTERPOLATION_GUARD := 4


func _initialize() -> void:
	_prepare.call_deferred()


func _prepare() -> void:
	var source := AudioStreamMP3.load_from_file(SOURCE)
	if source == null:
		push_error("Cannot decode music: " + SOURCE)
		quit(1)
		return
	var rate := int(AudioServer.get_mix_rate())
	var begin := roundi(LOOP_START_BEAT * 60.0 / BPM * rate)
	var end := roundi(LOOP_END_BEAT * 60.0 / BPM * rate)
	var cycle := end - begin
	var frame_count := ceili(source.get_length() * rate)
	if begin < 0 or cycle <= 0 or end >= frame_count or frame_count - end > cycle:
		push_error("Music beat markers must enclose a loop followed by a shorter reverb tail")
		quit(1)
		return
	var playback := source.instantiate_playback()
	playback.start()
	var samples := playback.mix_audio(1.0, frame_count)
	if samples.size() != frame_count:
		push_error("Could not decode the complete music track")
		quit(1)
		return
	var data := PackedByteArray()
	data.resize((end + cycle + INTERPOLATION_GUARD) * 4)
	var peak := 0.0
	for frame in range(end + cycle + INTERPOLATION_GUARD):
		var sample: Vector2
		if frame < end:
			sample = samples[frame]
		else:
			# Retain interpolation lookahead past loop_end instead of reading EOF silence.
			var offset := (frame - end) % cycle
			sample = samples[begin + offset]
			# Preserve the complete outgoing tail underneath the next repetition.
			if end + offset < samples.size():
				sample += samples[end + offset]
		peak = maxf(peak, maxf(absf(sample.x), absf(sample.y)))
		if peak > 1.0:
			push_error("Overlapping music clips; lower the source export level before rebuilding")
			quit(1)
			return
		data.encode_s16(frame * 4, roundi(sample.x * 32767.0))
		data.encode_s16(frame * 4 + 2, roundi(sample.y * 32767.0))
	var music := AudioStreamWAV.new()
	music.resource_name = "BG Music - 116 BPM, overlapping reverb"
	music.format = AudioStreamWAV.FORMAT_16_BITS
	music.stereo = true
	music.mix_rate = rate
	music.data = data
	music.loop_mode = AudioStreamWAV.LOOP_FORWARD
	# Play the original opening once, then repeat only the tail-overlapped section.
	music.loop_begin = end
	music.loop_end = end + cycle
	var error := ResourceSaver.save(music, OUTPUT, ResourceSaver.FLAG_COMPRESS)
	if error != OK:
		push_error("Cannot save prepared music: " + error_string(error))
		quit(1)
		return
	print("Music prepared: loop source %.9f -> %.9f s, cycle %.9f s, tail %.6f s, peak %.6f" % [
		float(begin) / rate, float(end) / rate, float(cycle) / rate,
		source.get_length() - float(end) / rate, peak
	])
	playback.stop()
	await create_timer(0.1).timeout
	quit()
