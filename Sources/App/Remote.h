#pragma once

// All HID and codec calls run on the app's main run loop.
void watch(void);
void finish(void);
int has_remote(void);
int connected(void);
void listen_keys(int enabled);
void edge(int down); // callback into App.m on Siri button transitions
int set_mic(int on);
void retry_f0(void);
void released(void);

// One Speex WB frame produces 320 signed 16-bit mono samples.
int init_codec(void);
int decode(char *data, int length, short *pcm);

// Optional 48 kHz stereo feed for BlackHole 2ch.
int open_output(void);
int play_pcm(const short *pcm);
void close_output(void);
