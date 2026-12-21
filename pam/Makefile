CC      ?= clang
CFLAGS  ?= -O2 -Wall -Wextra -Werror -fPIC
TARGET  = pam_faceunlock.so

$(TARGET): pam_faceunlock.c
	$(CC) $(CFLAGS) -bundle -o $@ $< -lpam

clean:
	rm -f $(TARGET)
