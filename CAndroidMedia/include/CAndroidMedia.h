// The NDK's media APIs.
//
// - Demuxing and hardware decoding with MediaCodec
// - Decoded images as hardware buffers with ImageReader
// - Audio output with AAudio
#ifndef UIKIT_CANDROIDMEDIA_H
#define UIKIT_CANDROIDMEDIA_H

#if defined(__ANDROID__)
#include <aaudio/AAudio.h>
#include <android/hardware_buffer.h>
#include <android/native_window.h>
#include <media/NdkImage.h>
#include <media/NdkImageReader.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaDataSource.h>
#include <media/NdkMediaExtractor.h>
#include <media/NdkMediaFormat.h>
#endif

#endif
