# 로컬에서 열어 보는 서버. 고친 파일이 바로 보이도록 캐시를 남기지 않습니다.  python3 serve.py 4180 <website 폴더>
import http.server as h,functools as f,sys
h.ThreadingHTTPServer.request_queue_size=256
class H(h.SimpleHTTPRequestHandler):
    def end_headers(s): s.send_header('Cache-Control','no-cache'); super().end_headers()
    def log_message(s,*a): pass
h.ThreadingHTTPServer(('127.0.0.1',int(sys.argv[1])),f.partial(H,directory=sys.argv[2])).serve_forever()
