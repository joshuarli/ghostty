layout(binding = 1, std140) uniform Globals {
    vec3  iResolution;
    float iTime;
    float iTimeDelta;
    float iFrameRate;
    int   iFrame;
#ifdef GHOSTTY_SPLIT_SAMPLER
    vec4 ghosttyChannelTimes[4];
#else
    float iChannelTime[4];
#endif
    vec3  iChannelResolution[4];
    vec4  iMouse;
    vec4  iDate;
    float iSampleRate;
    vec4  iCurrentCursor;
    vec4  iPreviousCursor;
    vec4  iCurrentCursorColor;
    vec4  iPreviousCursorColor;
    int   iCurrentCursorStyle;
    int   iPreviousCursorStyle;
    int   iCursorVisible;
    float iTimeCursorChange;
    float iTimeFocus;
    int iFocus;
    vec3  iPalette[256];
    vec3  iBackgroundColor;
    vec3  iForegroundColor;
    vec3  iCursorColor;
    vec3  iCursorText;
    vec3  iSelectionForegroundColor;
    vec3  iSelectionBackgroundColor;
};

#define CURSORSTYLE_BLOCK        0
#define CURSORSTYLE_BLOCK_HOLLOW 1
#define CURSORSTYLE_BAR          2
#define CURSORSTYLE_UNDERLINE    3
#define CURSORSTYLE_LOCK         4

#ifdef GHOSTTY_SPLIT_SAMPLER
// Metal scalar arrays have a four-byte stride. The engine uses std140.
#define iChannelTime float[4](ghosttyChannelTimes[0].x, ghosttyChannelTimes[1].x, ghosttyChannelTimes[2].x, ghosttyChannelTimes[3].x)
layout(binding = 0) uniform texture2D ghosttyTexture;
layout(binding = 2) uniform sampler ghosttySampler;
#define iChannel0 sampler2D(ghosttyTexture, ghosttySampler)
#else
layout(binding = 0) uniform sampler2D iChannel0;

// These are unused currently by Ghostty:
// layout(binding = 1) uniform sampler2D iChannel1;
// layout(binding = 2) uniform sampler2D iChannel2;
// layout(binding = 3) uniform sampler2D iChannel3;

layout(location = 0) in vec4 gl_FragCoord;
#endif
layout(location = 0) out vec4 _fragColor;

#define texture2D texture

#ifndef GHOSTTY_SPLIT_SAMPLER
void mainImage( out vec4 fragColor, in vec2 fragCoord );
void main() { mainImage (_fragColor, gl_FragCoord.xy); }
#endif
