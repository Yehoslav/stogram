package main

import "core:fmt"
import "core:os"
import "core:strings"

PID_FILE :: "/tmp/stogram.pid"

check_single_instance :: proc() -> bool {
	fd, err := os.open(PID_FILE, {.Write, .Create, .Excl})
	if err == nil {
		defer os.close(fd)
		pid_str := fmt.tprintf("%d\n", os.get_pid())
		_, _ = os.write(fd, transmute([]byte)pid_str)
		return true
	}
	data, read_err := os.read_entire_file(PID_FILE, context.temp_allocator)
	if read_err == nil && len(data) > 0 {
		pid := strings.trim_right(string(data), "\n\r")
		if len(pid) > 0 {
			comm_path := fmt.tprintf("/proc/%s/comm", pid)
			if comm_data, comm_err := os.read_entire_file(comm_path, context.temp_allocator);
			   comm_err == nil {
				comm := strings.trim_right(string(comm_data), "\n\r")
				if comm == "stogram" {
					fmt.eprintfln(
						"WARNING: StoGram is already running (PID %s).\n" +
						"Close the other instance or remove %s",
						pid,
						PID_FILE,
					)
					return false
				}
			}
		}
	}
	os.remove(PID_FILE)
	fd2, err2 := os.open(PID_FILE, {.Write, .Create, .Trunc})
	if err2 != nil {return true}
	defer os.close(fd2)
	pid_str := fmt.tprintf("%d\n", os.get_pid())
	_, _ = os.write(fd2, transmute([]byte)pid_str)
	return true
}

cleanup_pid_file :: proc() {
	os.remove(PID_FILE)
}
