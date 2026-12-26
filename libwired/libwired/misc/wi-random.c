/* $Id$ */

/*
 *  Copyright (c) 2008-2009 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
 *  All rights reserved.
 *
 *  Redistribution and use in source and binary forms, with or without
 *  modification, are permitted provided that the following conditions
 *  are met:
 *  1. Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 *  2. Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT,
 * INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 * STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
 * ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 */

#include "config.h"

#include <fcntl.h>
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>

#include <wired/wi-private.h>
#include <wired/wi-random.h>
#include <wired/wi-system.h>


void wi_random_register(void) {
}



void wi_random_initialize(void) {
	unsigned int	seed;
	
	/* for programs that use random() where the numbers are not secret */
	wi_random_get_bytes(&seed, sizeof(seed));
	
#ifdef HAVE_SRANDOM
	srandom(seed);
#else
	srand(seed);
#endif
}



#pragma mark -

void wi_random_get_bytes(void *buffer, wi_uinteger_t length) {
#ifdef HAVE_ARC4RANDOM_BUF
	arc4random_buf(buffer, length);
#else
	unsigned char	*p = buffer;
	ssize_t			bytes;
	int				fd;
	
	/* keys and passwords depend on these bytes, so there is no weaker fallback */
	fd = open("/dev/urandom", O_RDONLY);
	
	if(fd < 0)
		wi_abort();
	
	while(length > 0) {
		bytes = read(fd, p, length);
		
		if(bytes > 0) {
			p += bytes;
			length -= bytes;
		}
		else if(bytes == 0 || errno != EINTR) {
			wi_abort();
		}
	}
	
	close(fd);
#endif
}
