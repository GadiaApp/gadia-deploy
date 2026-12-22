# A small SSH server, to try the backups over SFTP
FROM alpine:3.23
RUN apk add --no-cache openssh-server openssh-sftp-server \
  && ssh-keygen -A \
  && adduser -D backup \
  && passwd -u backup \
  && install -d -o backup -g backup -m 700 /home/backup/.ssh /backups
CMD ["/usr/sbin/sshd", "-D", "-e", "-o", "PasswordAuthentication=no"]
