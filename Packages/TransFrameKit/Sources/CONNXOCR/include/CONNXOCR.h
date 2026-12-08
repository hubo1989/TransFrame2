#ifndef CONNXOCR_H
#define CONNXOCR_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CONNXOCRSession CONNXOCRSession;

typedef struct {
    float x;
    float y;
    float width;
    float height;
    float angle_deg;
    float score;
    float quad[8]; // x0, y0, x1, y1, x2, y2, x3, y3
} CONNXOCRBox;

typedef struct {
    CONNXOCRBox *boxes;
    size_t count;
} CONNXOCRDetResult;

typedef struct {
    char *text;
    float confidence;
} CONNXOCRRecItem;

typedef struct {
    CONNXOCRRecItem *items;
    size_t count;
} CONNXOCRRecResult;

int connx_ocr_load_runtime(const char *dylib_path, char **error_out);

CONNXOCRSession *connx_ocr_create(
    const char *det_model_path,
    const char *rec_model_path,
    const char *keys_path,
    int intra_threads,
    char **error_out
);

void connx_ocr_destroy(CONNXOCRSession *session);

int connx_ocr_detect(
    CONNXOCRSession *session,
    const float *chw_data,
    int height,
    int width,
    float thresh,
    float box_thresh,
    float unclip_ratio,
    int max_candidates,
    CONNXOCRDetResult *out_result,
    char **error_out
);

void connx_ocr_free_det_result(CONNXOCRDetResult *result);

int connx_ocr_recognize_batch(
    CONNXOCRSession *session,
    const float *chw_batch_data,
    int batch_size,
    int height,
    int width,
    CONNXOCRRecResult *out_result,
    char **error_out
);

void connx_ocr_free_rec_result(CONNXOCRRecResult *result);

void connx_ocr_free_string(char *str);

#ifdef __cplusplus
}
#endif

#endif // CONNXOCR_H
