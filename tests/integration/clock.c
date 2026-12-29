/* Loaded into a daemon, this gives it a clock that a test can set: the file named by WIRED_TEST_CLOCK holds the seconds,
   as a 64 bit integer, that are added to the time of the system. */

#include <sys/mman.h>
#include <sys/time.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#define CLOCK_REPLACE(new, old) \
	__attribute__((used, section("__DATA,__interpose"))) static const struct { \
		const void *replacement, *original; \
	} clock_replace_##old = { (const void *) new, (const void *) old }



static int64_t clock_offset(void) {
	static _Atomic(volatile int64_t *)	offset;
	const char							*path;
	void								*page;
	int									fd;
	
	if(!offset) {
		path = getenv("WIRED_TEST_CLOCK");
		
		if(!path || (fd = open(path, O_RDONLY)) < 0)
			return 0;
		
		page = mmap(NULL, sizeof(int64_t), PROT_READ, MAP_SHARED, fd, 0);
		close(fd);
		
		if(page == MAP_FAILED)
			return 0;
		
		offset = page;
	}
	
	return *offset;
}



static int clock_gettimeofday(struct timeval *tv, void *tz) {
	int		result;
	
	result = gettimeofday(tv, tz);
	
	if(tv)
		tv->tv_sec += clock_offset();
	
	return result;
}



/* The deadline comes from the clock above */
static int clock_timedwait(pthread_cond_t *condition, pthread_mutex_t *mutex, const struct timespec *deadline) {
	struct timespec		time = *deadline;
	
	time.tv_sec -= clock_offset();
	
	return pthread_cond_timedwait(condition, mutex, &time);
}



CLOCK_REPLACE(clock_gettimeofday, gettimeofday);
CLOCK_REPLACE(clock_timedwait, pthread_cond_timedwait);
