:- initialization((main_thread(M), thread_self(T), thread_send_message(M, waiting(T)), thread_get_message(never))).
