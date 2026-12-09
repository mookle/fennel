# The image the suite runs in. It holds Python with the packages in
# requirements.txt, and the Docker CLI with the Compose plugin, so the host
# needs nothing but Docker. run.sh and check-code.sh build it.
FROM docker:29-cli AS docker

FROM python:3.15-slim
COPY --from=docker /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker /usr/local/libexec/docker/cli-plugins/docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose
# The suite is mounted read-only, so Python writes no bytecode beside it.
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt
