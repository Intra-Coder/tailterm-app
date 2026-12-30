#include "CMarkdown.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static unsigned size, depth, events;
static int check(void *data) {
    PreviewContext *context = data;
    assert(context->start <= context->end && context->end <= size);
    return 0;
}
static int enter(MD_BLOCKTYPE type, void *detail, void *data) {
    check(data);
    return ++depth > 64 || ++events > 600000;
}
static int leave(MD_BLOCKTYPE type, void *detail, void *data) {
    check(data);
    assert(depth);
    --depth;
    return 0;
}
static int open_span(MD_SPANTYPE type, void *detail, void *data) {
    return enter(MD_BLOCK_DOC, detail, data);
}
static int close_span(MD_SPANTYPE type, void *detail, void *data) {
    return leave(MD_BLOCK_DOC, detail, data);
}
static int text(MD_TEXTTYPE type, const char *bytes, MD_SIZE n, void *data) {
    check(data);
    if(type == MD_TEXT_ENTITY) entity_lookup(bytes, n);
    return ++events > 600000;
}
int main(void) {
    MD_PARSER parser = {0, PREVIEW_FLAGS, enter, leave, open_span, close_span, text, NULL, NULL};
    PreviewContext ctx = {NULL, check, 0, 0};
    char *bytes = malloc(1 << 20);
    assert(bytes);
    size = fread(bytes, 1, 1 << 20, stdin);
    int status = md_parse(bytes, size, &parser, &ctx);
    assert((status == 0 && depth == 0) || (status == 1 && (depth > 64 || events > 600000)));
    free(bytes);
}
