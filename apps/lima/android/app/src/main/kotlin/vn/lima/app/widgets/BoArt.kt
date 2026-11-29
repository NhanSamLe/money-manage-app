package vn.lima.app.widgets

import vn.lima.app.R

/** Bơ art in LiMa's drawables (explicit references so release resource shrinking keeps every frame).
 * Stills: apps/lima/assets/brand/companion/png (288 px). Animation frames: scripts/gen-bo-frames.py. */
object BoArt {
    /** Still frame per mood state; accent "sunrise" (life) or "emerald" (money). */
    fun still(state: String, accent: String): Int = if (accent == "emerald") when (state) {
        "celebrate" -> R.drawable.bo_celebrate_emerald
        "concerned" -> R.drawable.bo_concerned_emerald
        "curious" -> R.drawable.bo_curious_emerald
        "idle" -> R.drawable.bo_idle_emerald
        "listening" -> R.drawable.bo_listening_emerald
        "offline" -> R.drawable.bo_offline_emerald
        "proud" -> R.drawable.bo_proud_emerald
        "sleepy" -> R.drawable.bo_sleepy_emerald
        "supportive" -> R.drawable.bo_supportive_emerald
        "talking" -> R.drawable.bo_talking_emerald
        "thinking" -> R.drawable.bo_thinking_emerald
        "wave" -> R.drawable.bo_wave_emerald
        else -> R.drawable.bo_idle_emerald
    } else when (state) {
        "celebrate" -> R.drawable.bo_celebrate_sunrise
        "concerned" -> R.drawable.bo_concerned_sunrise
        "curious" -> R.drawable.bo_curious_sunrise
        "idle" -> R.drawable.bo_idle_sunrise
        "listening" -> R.drawable.bo_listening_sunrise
        "offline" -> R.drawable.bo_offline_sunrise
        "proud" -> R.drawable.bo_proud_sunrise
        "sleepy" -> R.drawable.bo_sleepy_sunrise
        "supportive" -> R.drawable.bo_supportive_sunrise
        "talking" -> R.drawable.bo_talking_sunrise
        "thinking" -> R.drawable.bo_thinking_sunrise
        "wave" -> R.drawable.bo_wave_sunrise
        else -> R.drawable.bo_idle_sunrise
    }

    /** 8 frames of a loop (idle | wave | celebrate). */
    fun frames(loop: String, accent: String): IntArray = when ("${loop}_$accent") {
        "wave_sunrise" -> intArrayOf(R.drawable.bo_anim_wave_0_sunrise, R.drawable.bo_anim_wave_1_sunrise, R.drawable.bo_anim_wave_2_sunrise, R.drawable.bo_anim_wave_3_sunrise, R.drawable.bo_anim_wave_4_sunrise, R.drawable.bo_anim_wave_5_sunrise, R.drawable.bo_anim_wave_6_sunrise, R.drawable.bo_anim_wave_7_sunrise)
        "wave_emerald" -> intArrayOf(R.drawable.bo_anim_wave_0_emerald, R.drawable.bo_anim_wave_1_emerald, R.drawable.bo_anim_wave_2_emerald, R.drawable.bo_anim_wave_3_emerald, R.drawable.bo_anim_wave_4_emerald, R.drawable.bo_anim_wave_5_emerald, R.drawable.bo_anim_wave_6_emerald, R.drawable.bo_anim_wave_7_emerald)
        "celebrate_sunrise" -> intArrayOf(R.drawable.bo_anim_celebrate_0_sunrise, R.drawable.bo_anim_celebrate_1_sunrise, R.drawable.bo_anim_celebrate_2_sunrise, R.drawable.bo_anim_celebrate_3_sunrise, R.drawable.bo_anim_celebrate_4_sunrise, R.drawable.bo_anim_celebrate_5_sunrise, R.drawable.bo_anim_celebrate_6_sunrise, R.drawable.bo_anim_celebrate_7_sunrise)
        "celebrate_emerald" -> intArrayOf(R.drawable.bo_anim_celebrate_0_emerald, R.drawable.bo_anim_celebrate_1_emerald, R.drawable.bo_anim_celebrate_2_emerald, R.drawable.bo_anim_celebrate_3_emerald, R.drawable.bo_anim_celebrate_4_emerald, R.drawable.bo_anim_celebrate_5_emerald, R.drawable.bo_anim_celebrate_6_emerald, R.drawable.bo_anim_celebrate_7_emerald)
        "idle_emerald" -> intArrayOf(R.drawable.bo_anim_idle_0_emerald, R.drawable.bo_anim_idle_1_emerald, R.drawable.bo_anim_idle_2_emerald, R.drawable.bo_anim_idle_3_emerald, R.drawable.bo_anim_idle_4_emerald, R.drawable.bo_anim_idle_5_emerald, R.drawable.bo_anim_idle_6_emerald, R.drawable.bo_anim_idle_7_emerald)
        else -> intArrayOf(R.drawable.bo_anim_idle_0_sunrise, R.drawable.bo_anim_idle_1_sunrise, R.drawable.bo_anim_idle_2_sunrise, R.drawable.bo_anim_idle_3_sunrise, R.drawable.bo_anim_idle_4_sunrise, R.drawable.bo_anim_idle_5_sunrise, R.drawable.bo_anim_idle_6_sunrise, R.drawable.bo_anim_idle_7_sunrise)
    }

    fun body(accent: String): Int = if (accent == "emerald") R.drawable.bo_body_emerald else R.drawable.bo_body_sunrise
}
