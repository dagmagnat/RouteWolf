/* SPDX-License-Identifier: GPL-2.0-only
 * Small native frontend to Igor Pavlov's public-domain LZMA SDK 4.65 C encoder.
 * Write a real known-size/no-EOS LZMA-alone stream for the stock C20 U-Boot.
 * SDK sources are downloaded with a pinned SHA256 by the build workflow.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include "LzmaEnc.h"

#ifdef _WIN32
typedef wchar_t argchar;
#define ENTRY wmain
#define TXT(x) L##x
#define CMP wcscmp
#define NCMP wcsncmp
#define NUMBER wcstol
#define OPEN _wfopen
#else
typedef char argchar;
#define ENTRY main
#define TXT(x) x
#define CMP strcmp
#define NCMP strncmp
#define NUMBER strtol
#define OPEN fopen
#endif

static void *allocate(void *ctx, size_t size) { (void)ctx; return malloc(size); }
static void release(void *ctx, void *ptr) { (void)ctx; free(ptr); }
static ISzAlloc allocator = { allocate, release };

static int option(const argchar *value, const argchar *prefix, int count) {
    argchar *end;
    long result;
    if (NCMP(value, prefix, count)) return -1;
    result = NUMBER(value + count, &end, 10);
    if (end == value + count || *end || result < 0 || result > 27) return -1;
    return (int)result;
}

int ENTRY(int argc, argchar **argv) {
    FILE *input = NULL, *output = NULL;
    long length;
    Byte *plain = NULL, *packed = NULL, header[13];
    SizeT packed_size, properties_size = 5;
    CLzmaEncProps props;
    int lc, lp, pb, exponent, code = 1, i;
    if (argc != 8 || CMP(argv[1], TXT("e"))) {
        fprintf(stderr, "Usage: lzma-known-size e input output -lc1 -lp2 -pb2 -d23\n");
        return 2;
    }
    lc = option(argv[4], TXT("-lc"), 3);
    lp = option(argv[5], TXT("-lp"), 3);
    pb = option(argv[6], TXT("-pb"), 3);
    exponent = option(argv[7], TXT("-d"), 2);
    if (lc < 0 || lc > 8 || lp < 0 || lp > 4 || pb < 0 || pb > 4 ||
        exponent < 12 || exponent > 27) return 2;
    input = OPEN(argv[2], TXT("rb"));
    if (!input || fseek(input, 0, SEEK_END) || (length = ftell(input)) <= 0 ||
        length > 32 * 1024 * 1024 || fseek(input, 0, SEEK_SET)) goto done;
    plain = (Byte *)malloc((size_t)length);
    packed_size = (SizeT)length + (SizeT)length / 3 + 4096;
    packed = (Byte *)malloc(packed_size);
    if (!plain || !packed || fread(plain, 1, (size_t)length, input) != (size_t)length) goto done;
    LzmaEncProps_Init(&props);
    props.dictSize = (UInt32)1 << exponent;
    props.lc = lc; props.lp = lp; props.pb = pb;
    props.algo = 1; props.fb = 128; props.btMode = 1;
    props.numHashBytes = 4; props.mc = 80; props.numThreads = 1;
    props.writeEndMark = 0;
    if (LzmaEncode(packed, &packed_size, plain, (SizeT)length, &props,
                   header, &properties_size, 0, NULL, &allocator, &allocator) != SZ_OK ||
        properties_size != 5) goto done;
    for (i = 0; i < 8; ++i) header[5+i] = (Byte)((UInt64)length >> (8*i));
    output = OPEN(argv[3], TXT("wb"));
    if (!output || fwrite(header, 1, 13, output) != 13 ||
        fwrite(packed, 1, packed_size, output) != packed_size || fflush(output)) goto done;
    code = 0;
done:
    if (input) fclose(input);
    if (output && fclose(output)) code = 1;
    free(plain); free(packed);
    if (code) fprintf(stderr, "LZMA encoding failed; output must not be used.\n");
    return code;
}
