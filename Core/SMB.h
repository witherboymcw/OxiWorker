#include <stdint.h>
#include <sys/types.h>
#include "smb2/smb2.h"
#include "smb2/libsmb2.h"
#include "smb2/libsmb2-raw.h"
#include "smb2/libsmb2-share-enum.h"
int oxi_move(struct smb2_context *, const char *, const char *, int);
