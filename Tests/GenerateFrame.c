// Encode a deterministic tone, never record a user's microphone.
#include <math.h>
#include <speex/speex.h>
#include <stdio.h>

int main(void) {
    void *encoder = speex_encoder_init(&speex_wb_mode);
    if (!encoder) return 1;
    int quality = 8;
    speex_encoder_ctl(encoder, SPEEX_SET_QUALITY, &quality);
    SpeexBits bits;
    speex_bits_init(&bits);
    short sample[320];
    for (int i = 0; i < 320; i++)
        sample[i] = (short)(12000 * sin(i * (2 * M_PI * 500 / 16000)));
    speex_encode_int(encoder, sample, &bits);
    char data[128];
    int size = speex_bits_write(&bits, data, sizeof(data));
    speex_bits_destroy(&bits);
    speex_encoder_destroy(encoder);
    if (size != 70) return 2;
    return fwrite(data, 1, size, stdout) == 70 ? 0 : 3;
}
