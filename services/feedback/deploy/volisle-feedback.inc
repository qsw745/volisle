location ^~ /volisle/feedback/ {
    if ($host != qisw.top) { return 404; }
    client_max_body_size 2m;
    client_body_timeout 20s;
    access_log off;
    proxy_request_buffering off;
    proxy_buffering off;
    proxy_cache off;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header Cookie "";
    proxy_set_header Connection "";
    proxy_read_timeout 35s;
    proxy_pass http://unix:/etc/nginx/conf.d/volisle-feedback.sock;
}
