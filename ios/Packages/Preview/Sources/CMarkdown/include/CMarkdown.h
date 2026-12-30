#ifndef TAILTERM_MARKDOWN_H
#define TAILTERM_MARKDOWN_H
#include "../upstream/md4c.h"
#include "../upstream/entity.h"

// Only the synchronous md_parse call borrows this context.
typedef struct {
    void *builder;
    int (*checkpoint)(void *);
    unsigned start, end;
} PreviewContext;

enum { PREVIEW_FLAGS = (MD_FLAG_TABLES | MD_FLAG_TASKLISTS | MD_FLAG_STRIKETHROUGH | \
                       MD_FLAG_ADMONITIONS | MD_FLAG_PERMISSIVEURLAUTOLINKS | \
                       MD_FLAG_PERMISSIVEEMAILAUTOLINKS) };
#endif
